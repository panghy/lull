require "base64"
require "fileutils"
require "json"
require "shellwords"
require "tempfile"

# Resolves App Store Connect API credentials and turns them into xcodebuild
# flags so headless runs (no Xcode GUI login) can sign with cloud-managed certs.
module AscSigningHelpers
  class Error < StandardError; end

  DEFAULT_JSON_PATH = File.join(Dir.home, ".appstoreconnect", "fastlane_api_key.json")
  BASE_ARGS = "-allowProvisioningUpdates".freeze

  module_function

  def expand(path, env)
    home = env["HOME"].to_s.empty? ? Dir.home : env["HOME"]
    File.expand_path(path.sub(/\A~(?=\/|\z)/, home))
  end

  def pem_from(content)
    text = content.to_s.strip
    return text + "\n" if text.include?("PRIVATE KEY-----")
    decoded = Base64.decode64(text)
    unless decoded.include?("PRIVATE KEY-----")
      raise Error, "App Store Connect key content is neither a PEM nor base64-encoded PEM"
    end
    decoded.strip + "\n"
  end

  # Returns { key_id:, issuer_id:, key_filepath: } or { key_id:, issuer_id:, key_content: (PEM) }, or nil.
  def resolve_credentials(env: ENV, default_json_path: DEFAULT_JSON_PATH)
    key_id = env["ASC_KEY_ID"].to_s.strip
    issuer = env["ASC_ISSUER_ID"].to_s.strip
    path = env["ASC_KEY_FILEPATH"].to_s.strip
    content = env["ASC_KEY_CONTENT"].to_s.strip

    if [key_id, issuer, path, content].any? { |v| !v.empty? }
      missing = []
      missing << "ASC_KEY_ID" if key_id.empty?
      missing << "ASC_ISSUER_ID" if issuer.empty?
      missing << "ASC_KEY_FILEPATH or ASC_KEY_CONTENT" if path.empty? && content.empty?
      raise Error, "Incomplete ASC_* environment credentials; missing: #{missing.join(', ')}" unless missing.empty?

      return { key_id: key_id, issuer_id: issuer, key_filepath: checked_file(path, env, "ASC_KEY_FILEPATH") } unless path.empty?
      return { key_id: key_id, issuer_id: issuer, key_content: pem_from(content) }
    end

    explicit = env["ASC_API_KEY_JSON_PATH"].to_s.strip
    json_path = explicit.empty? ? default_json_path : expand(explicit, env)
    if explicit.empty?
      return nil unless json_path && File.file?(json_path)
    elsif !File.file?(json_path)
      raise Error, "ASC_API_KEY_JSON_PATH does not exist: #{json_path}"
    end
    from_json(json_path, env)
  end

  def from_json(json_path, env)
    data = begin
      JSON.parse(File.read(json_path))
    rescue JSON::ParserError
      raise Error, "App Store Connect API key JSON is not valid JSON: #{json_path}"
    end
    raise Error, "App Store Connect API key JSON must be a JSON object: #{json_path}" unless data.is_a?(Hash)

    key_id = data["key_id"].to_s.strip
    issuer = data["issuer_id"].to_s.strip
    fp = data["key_filepath"].to_s.strip
    key = data["key"].to_s.strip
    if key_id.empty? || issuer.empty? || (fp.empty? && key.empty?)
      raise Error, "App Store Connect API key JSON needs key_id, issuer_id, and key or key_filepath: #{json_path}"
    end
    return { key_id: key_id, issuer_id: issuer, key_filepath: checked_file(fp, env, "key_filepath") } unless fp.empty?
    { key_id: key_id, issuer_id: issuer, key_content: pem_from(key) }
  end

  def checked_file(path, env, label)
    expanded = expand(path, env)
    raise Error, "#{label} does not exist: #{expanded}" unless File.file?(expanded)
    expanded
  end

  # Params for fastlane's app_store_connect_api_key, or nil when nothing is configured.
  def build_asc_api_key_params(env: ENV, default_json_path: DEFAULT_JSON_PATH)
    creds = resolve_credentials(env: env, default_json_path: default_json_path)
    return nil unless creds
    params = { key_id: creds[:key_id], issuer_id: creds[:issuer_id], in_house: false }
    if creds[:key_filepath]
      params[:key_filepath] = creds[:key_filepath]
    else
      params[:key_content] = creds[:key_content]
      params[:is_key_content_base64] = false
    end
    params
  end

  def with_xcodebuild_signing_args(env: ENV, default_json_path: DEFAULT_JSON_PATH, base_args: BASE_ARGS)
    creds = resolve_credentials(env: env, default_json_path: default_json_path)
    return yield(base_args) unless creds

    temp = nil
    begin
      path = creds[:key_filepath]
      unless path
        temp = Tempfile.create(["lull-asc-key-", ".p8"])
        temp.chmod(0o600)
        temp.write(creds[:key_content])
        temp.close
        path = temp.path
      end
      yield [
        base_args,
        "-authenticationKeyPath", Shellwords.escape(path),
        "-authenticationKeyID", Shellwords.escape(creds[:key_id]),
        "-authenticationKeyIssuerID", Shellwords.escape(creds[:issuer_id])
      ].join(" ")
    ensure
      if temp
        temp.close unless temp.closed?
        File.delete(temp.path) if File.exist?(temp.path)
      end
    end
  end
end
