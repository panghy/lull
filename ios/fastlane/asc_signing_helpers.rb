require "base64"
require "fileutils"
require "json"
require "open3"
require "shellwords"
require "tempfile"
require "tmpdir"

# Resolves App Store Connect API credentials and turns them into xcodebuild
# flags so headless runs (no Xcode GUI login) can sign with cloud-managed certs.
module AscSigningHelpers
  class Error < StandardError; end

  DEFAULT_JSON_PATH = File.join(Dir.home, ".appstoreconnect", "fastlane_api_key.json")
  BASE_ARGS = "-allowProvisioningUpdates".freeze
  SYSTEM_RSYNC_PATH = "/usr/bin/rsync".freeze
  FALLBACK_SPACE_FREE_TMPDIR = "/tmp".freeze
  ALTOOL_RESUME_KEY = "CDUploaderStateInfoResumeFilePath".freeze
  ALTOOL_UPLOAD_SUCCEEDED_REGEX = /UPLOAD SUCCEEDED/i
  ALTOOL_ERROR_LINE_REGEX = Regexp.union(
    /(?:\*\*\*\s*)?ERROR\s*:/i,
    /(?:^|[\s\]>])ERROR\s+/,
    /\[(?:Application Loader|Transporter) Error Output\]/i,
    /\b(?:non-zero exit status|exited abnormally|Asset validation failed|Unable to authenticate|UPLOAD FAILED)\b/i
  )
  SIGNING_ARG_REDACTION_REGEX = /
    (-authenticationKey(?:Path|ID|IssuerID))
    ([ \t]+|=)
    (?:'[^']*'|"(?:\\.|[^"\\])*"|\\.|[^\s'"])+
  /x
  ANSI_ESCAPE_REGEX = /\e\[[0-9;]*m/

  module PrintTableRedaction
    def collect_rows(*args, **kwargs, &block)
      rows = super
      return rows unless Thread.current[:lull_redact_signing_table]
      AscSigningHelpers.redact_table_rows(rows)
    end

    def transform_output(rows, *args, **kwargs, &block)
      rows = AscSigningHelpers.redact_table_rows(rows) if Thread.current[:lull_redact_signing_table]
      super(rows, *args, **kwargs, &block)
    end
  end

  class RedactingUIProxy
    REDACTED_METHODS = %i[
      command command_output message important success error verbose deprecated
      header user_error! shell_error! build_failure! crash!
    ].freeze

    def initialize(target, &redactor)
      @target = target
      @redactor = redactor
    end

    def respond_to_missing?(name, include_private = false)
      @target.respond_to?(name, include_private)
    end

    def select(*args, **kwargs, &block)
      @target.public_send(:select, *args, **kwargs, &block)
    end

    def method_missing(name, *args, **kwargs, &block)
      if REDACTED_METHODS.include?(name) && !args.empty? && args.first.is_a?(String)
        args = [@redactor.call(args.first), *args[1..]]
      end
      @target.public_send(name, *args, **kwargs, &block)
    end
  end

  class CapturingUIProxy
    CAPTURED_METHODS = %i[important error message verbose command_output success].freeze

    attr_reader :lines

    def initialize(target)
      @target = target
      @lines = []
    end

    def respond_to_missing?(name, include_private = false)
      @target.respond_to?(name, include_private)
    end

    def select(*args, **kwargs, &block)
      @target.public_send(:select, *args, **kwargs, &block)
    end

    def method_missing(name, *args, **kwargs, &block)
      @lines << args.first.to_s if CAPTURED_METHODS.include?(name) && !args.empty?
      @target.public_send(name, *args, **kwargs, &block)
    end
  end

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

  def resolve_executable_on_path(binary, path_env)
    return nil if path_env.nil? || path_env.empty?
    path_env.split(File::PATH_SEPARATOR).each do |dir|
      next if dir.empty?
      candidate = File.join(dir, binary)
      return candidate if File.file?(candidate) && File.executable?(candidate)
    end
    nil
  end

  def same_executable_path?(a, b)
    return false if a.nil? || b.nil?
    File.realpath(a) == File.realpath(b)
  rescue SystemCallError
    File.expand_path(a) == File.expand_path(b)
  end

  # Prepends a temporary shim dir pointing only `rsync` to /usr/bin/rsync when another rsync
  # (e.g. Homebrew rsync 3.5+) precedes it on PATH, keeping all other tools on their normal PATH.
  def with_system_rsync_first(env: ENV, system_rsync: SYSTEM_RSYNC_PATH)
    unless system_rsync && !system_rsync.empty? && File.file?(system_rsync) && File.executable?(system_rsync)
      return yield
    end

    resolved = resolve_executable_on_path("rsync", env["PATH"])
    return yield if same_executable_path?(resolved, system_rsync)

    had_path = env.key?("PATH")
    original_path = env["PATH"]
    shim_dir = nil
    begin
      shim_dir = Dir.mktmpdir("lull-rsync-shim-")
      File.symlink(File.expand_path(system_rsync), File.join(shim_dir, "rsync"))
      env["PATH"] = if original_path.nil? || original_path.empty?
                      shim_dir
                    else
                      "#{shim_dir}#{File::PATH_SEPARATOR}#{original_path}"
                    end
      yield
    ensure
      if had_path
        env["PATH"] = original_path
      else
        env.delete("PATH")
      end
      FileUtils.rm_rf(shim_dir) if shim_dir
    end
  end

  def normalize_dir_path(path)
    return nil if path.nil?
    trimmed = path.to_s.strip
    return nil if trimmed.empty?
    stripped = trimmed.sub(%r{/+\z}, "")
    stripped.empty? ? "/" : stripped
  end

  def usable_space_free_dir?(path)
    candidate = normalize_dir_path(path)
    return false if candidate.nil? || candidate.match?(/\s/)
    return false unless File.directory?(candidate) && File.writable?(candidate)

    begin
      !File.realpath(candidate).match?(/\s/)
    rescue SystemCallError
      false
    end
  end

  def read_darwin_user_temp_dir(command_runner: nil)
    runner = command_runner || Open3.method(:capture3)
    stdout, _stderr, status = runner.call("getconf", "DARWIN_USER_TEMP_DIR")
    return nil unless status && status.respond_to?(:success?) && status.success?

    normalize_dir_path(stdout)
  rescue SystemCallError
    nil
  end

  def resolve_space_free_tmpdir_base(
    darwin_tmp_dir: nil,
    fallback_dir: FALLBACK_SPACE_FREE_TMPDIR,
    command_runner: nil
  )
    primary = if darwin_tmp_dir.nil?
                read_darwin_user_temp_dir(command_runner: command_runner)
              else
                normalize_dir_path(darwin_tmp_dir)
              end
    return primary if usable_space_free_dir?(primary)

    fallback = normalize_dir_path(fallback_dir)
    return fallback if usable_space_free_dir?(fallback)

    raise Error,
          "Unable to resolve a writable space-free temp directory for altool upload " \
          "(darwin_tmp_dir=#{primary.inspect}, fallback_dir=#{fallback.inspect})"
  end

  # Runs a block (e.g. altool upload) with TMPDIR pointed at a fresh space-free scratch directory
  # under DARWIN_USER_TEMP_DIR (falling back to /tmp), restoring TMPDIR and deleting the scratch
  # directory on exit even if the block raises.
  def with_space_free_tmpdir(
    env: ENV,
    darwin_tmp_dir: nil,
    prefix: "lull-altool-",
    fallback_dir: FALLBACK_SPACE_FREE_TMPDIR,
    command_runner: nil
  )
    if prefix.to_s.match?(/\s/)
      raise Error, "altool temp dir prefix must not contain whitespace: #{prefix.inspect}"
    end

    base_dir = resolve_space_free_tmpdir_base(
      darwin_tmp_dir: darwin_tmp_dir,
      fallback_dir: fallback_dir,
      command_runner: command_runner
    )

    had_tmpdir = env.key?("TMPDIR")
    prev_tmpdir = env["TMPDIR"]
    scratch_dir = nil
    swapped = false

    begin
      scratch_dir = Dir.mktmpdir(prefix, base_dir)
      resolved_scratch = begin
        File.realpath(scratch_dir)
      rescue SystemCallError
        scratch_dir
      end
      if scratch_dir.match?(/\s/) || resolved_scratch.match?(/\s/)
        raise Error, "Created altool scratch temp directory contains whitespace: #{scratch_dir.inspect}"
      end

      env["TMPDIR"] = scratch_dir
      swapped = true
      yield(scratch_dir)
    ensure
      if swapped
        if had_tmpdir
          env["TMPDIR"] = prev_tmpdir
        else
          env.delete("TMPDIR")
        end
      end
      FileUtils.rm_rf(scratch_dir) if scratch_dir
    end
  end

  # Strictly fail-closed classifier for Xcode 26 altool's spurious CDUploaderStateInfoResumeFilePath error.
  # Returns true ONLY when a non-error line confirms UPLOAD SUCCEEDED and every error line references that key.
  def harmless_altool_resume_error?(output)
    return false if output.nil?

    raw_lines = output.is_a?(Array) ? output.flat_map { |line| line.to_s.lines } : output.to_s.lines
    cleaned = raw_lines.map { |line| line.gsub(ANSI_ESCAPE_REGEX, "").strip }.reject(&:empty?)
    return false if cleaned.empty?

    error_lines, non_error_lines = cleaned.partition { |line| ALTOOL_ERROR_LINE_REGEX.match?(line) }
    return false if error_lines.empty?
    return false unless non_error_lines.any? { |line| ALTOOL_UPLOAD_SUCCEEDED_REGEX.match?(line) }

    error_lines.all? { |line| line.include?(ALTOOL_RESUME_KEY) }
  end

  def ipa_bundle_versions(ipa_path)
    raise Error, "IPA not found: #{ipa_path}" unless ipa_path && File.file?(ipa_path)
    parse_info_plist_versions(extract_ipa_info_plist(ipa_path))
  end

  def extract_ipa_info_plist(ipa_path)
    list_out, list_err, list_status = begin
      Open3.capture3("unzip", "-Z", "-1", ipa_path)
    rescue Errno::ENOENT
      return extract_ipa_info_plist_with_python(ipa_path)
    end
    raise Error, "Failed to inspect IPA #{ipa_path}: #{list_err}" unless list_status.success?

    entry = list_out.lines.map(&:strip).select { |n| n.match?(%r{\APayload/[^/]+\.app/Info\.plist\z}) }.min_by(&:length)
    raise Error, "No Payload/*.app/Info.plist found inside #{ipa_path}" unless entry

    plist_bytes, err, status = Open3.capture3("unzip", "-p", ipa_path, entry, binmode: true)
    raise Error, "Failed to extract #{entry} from #{ipa_path}: #{err}" unless status.success?
    plist_bytes
  end

  def extract_ipa_info_plist_with_python(ipa_path)
    py = <<~'PY'
      import re, sys, zipfile
      with zipfile.ZipFile(sys.argv[1], "r") as zf:
          matches = [n for n in zf.namelist() if re.match(r"^Payload/[^/]+\.app/Info\.plist$", n)]
          if not matches:
              sys.stderr.write("No Payload/*.app/Info.plist found")
              sys.exit(2)
          matches.sort(key=len)
          sys.stdout.buffer.write(zf.read(matches[0]))
    PY
    plist_bytes, err, status = Open3.capture3("python3", "-c", py, ipa_path, binmode: true)
    raise Error, "Failed to extract Info.plist from #{ipa_path}: #{err}" unless status.success?
    plist_bytes
  end

  def parse_info_plist_versions(plist_bytes)
    raise Error, "Empty Info.plist data" if plist_bytes.nil? || plist_bytes.empty?

    parsed = if plist_bytes.b.start_with?("bplist".b)
               parse_binary_plist_versions(plist_bytes)
             else
               parse_xml_plist_versions(plist_bytes)
             end

    app_version = parsed[:app_version].to_s.strip
    build_number = parsed[:build_number].to_s.strip
    if app_version.empty? || build_number.empty?
      raise Error, "Info.plist missing CFBundleShortVersionString or CFBundleVersion"
    end
    { app_version: app_version, build_number: build_number }
  end

  def parse_binary_plist_versions(plist_bytes)
    xml_out, stderr, status = begin
      Open3.capture3("plutil", "-convert", "xml1", "-o", "-", "-", stdin_data: plist_bytes, binmode: true)
    rescue Errno::ENOENT
      return parse_plist_with_python(plist_bytes)
    end
    raise Error, "Failed to convert binary Info.plist via plutil: #{stderr}" unless status.success?

    parse_xml_plist_versions(xml_out)
  end

  def parse_xml_plist_versions(plist_bytes)
    begin
      require "rexml/document"
    rescue LoadError
      return parse_plist_with_python(plist_bytes)
    end

    doc = begin
      REXML::Document.new(plist_bytes.dup.force_encoding(Encoding::UTF_8))
    rescue REXML::ParseException => e
      raise Error, "Invalid Info.plist XML: #{e.message}"
    end

    dict = doc.elements["plist/dict"]
    raise Error, "Info.plist XML missing root <plist><dict>" unless dict

    values = {}
    pending_key = nil
    dict.elements.each do |el|
      if el.name == "key"
        pending_key = el.text.to_s
      elsif pending_key
        values[pending_key] = el.text.to_s if el.name == "string"
        pending_key = nil
      end
    end
    { app_version: values["CFBundleShortVersionString"], build_number: values["CFBundleVersion"] }
  end

  def parse_plist_with_python(plist_bytes)
    py = "import json, plistlib, sys; d = plistlib.loads(sys.stdin.buffer.read()); " \
         "print(json.dumps({'CFBundleShortVersionString': d.get('CFBundleShortVersionString'), 'CFBundleVersion': d.get('CFBundleVersion')}))"
    stdout, stderr, status = Open3.capture3("python3", "-c", py, stdin_data: plist_bytes, binmode: true)
    raise Error, "Failed to parse Info.plist: #{stderr}" unless status.success?

    data = JSON.parse(stdout)
    { app_version: data["CFBundleShortVersionString"], build_number: data["CFBundleVersion"] }
  rescue JSON::ParserError => e
    raise Error, "Failed to decode Info.plist JSON: #{e.message}"
  end

  def redact_signing_args(text)
    return text unless text.is_a?(String)
    text.gsub(SIGNING_ARG_REDACTION_REGEX, '\1\2[REDACTED]')
  end

  def redact_table_rows(rows)
    return rows unless rows.is_a?(Array)
    rows.map do |row|
      if row.is_a?(Array)
        row.map { |cell| cell.is_a?(String) ? redact_signing_args(cell) : cell }
      elsif row.is_a?(String)
        redact_signing_args(row)
      else
        row
      end
    end
  end

  def default_fastlane_ui
    defined?(FastlaneCore::UI) ? FastlaneCore::UI : nil
  end

  def default_fastlane_print_table
    if defined?(FastlaneCore) && !defined?(FastlaneCore::PrintTable)
      begin
        require "fastlane_core/print_table"
      rescue LoadError
        nil
      end
    end
    defined?(FastlaneCore::PrintTable) ? FastlaneCore::PrintTable : nil
  end

  # Masks ASC signing flags in gym's PrintTable summary and UI command logs while passing real flags to xcodebuild.
  def with_redacted_gym_output(print_table: default_fastlane_print_table, ui_class: default_fastlane_ui)
    prev_flag = Thread.current[:lull_redact_signing_table]
    if print_table && !print_table.singleton_class.ancestors.include?(PrintTableRedaction)
      print_table.singleton_class.prepend(PrintTableRedaction)
    end

    prev_ui = nil
    swapped_ui = false
    if ui_class && ui_class.respond_to?(:ui_object) && ui_class.respond_to?(:ui_object=)
      prev_ui = ui_class.ui_object
      if prev_ui
        ui_class.ui_object = RedactingUIProxy.new(prev_ui) { |s| redact_signing_args(s) }
        swapped_ui = true
      end
    end

    Thread.current[:lull_redact_signing_table] = true
    yield
  ensure
    Thread.current[:lull_redact_signing_table] = prev_flag
    ui_class.ui_object = prev_ui if swapped_ui
  end

  def with_captured_ui_output(ui_class: default_fastlane_ui)
    lines = []
    prev_ui = nil
    swapped_ui = false
    if ui_class && ui_class.respond_to?(:ui_object) && ui_class.respond_to?(:ui_object=)
      prev_ui = ui_class.ui_object
      if prev_ui
        proxy = CapturingUIProxy.new(prev_ui)
        lines = proxy.lines
        ui_class.ui_object = proxy
        swapped_ui = true
      end
    end

    yield(lines)
  ensure
    ui_class.ui_object = prev_ui if swapped_ui
  end

  def parse_bool(value, default)
    return default if value.nil?
    return value if value == true || value == false
    text = value.to_s.strip.downcase
    return default if text.empty?
    %w[1 true yes y].include?(text)
  end

  def resolve_option_or_env_bool(options, key, env, env_key, default)
    opts = options || {}
    raw = if opts.key?(key)
            opts[key]
          elsif opts.key?(key.to_s)
            opts[key.to_s]
          end
    unless raw.nil? || (raw.is_a?(String) && raw.strip.empty?)
      return parse_bool(raw, default)
    end

    env_val = env && env[env_key]
    unless env_val.nil? || env_val.to_s.strip.empty?
      return parse_bool(env_val, default)
    end

    default
  end

  # Computes TestFlight external distribution and Beta App Review submission flags.
  # Defaults to external submission when waiting for processing with non-empty groups (e.g. Family).
  def beta_distribution_flags(options: {}, env: ENV, wait_processing: true, groups: [])
    default_external = !!wait_processing && !Array(groups).empty?
    distribute_external = resolve_option_or_env_bool(
      options, :distribute_external, env, "TESTFLIGHT_DISTRIBUTE_EXTERNAL", default_external
    )
    submit_beta_review = resolve_option_or_env_bool(
      options, :submit_beta_review, env, "TESTFLIGHT_SUBMIT_BETA_REVIEW", distribute_external
    )
    { distribute_external: distribute_external, submit_beta_review: submit_beta_review }
  end
end
