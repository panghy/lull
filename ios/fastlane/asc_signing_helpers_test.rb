require "minitest/autorun"
require "base64"
require "json"
require "tmpdir"
require "fileutils"
require_relative "asc_signing_helpers"

class AscSigningHelpersTest < Minitest::Test
  PEM = ["-----BEGIN " + "PRIVATE KEY-----", "ZmFrZQ==", "-----END " + "PRIVATE KEY-----", ""].join("\n")

  def setup
    @dir = Dir.mktmpdir("asc-helpers-test")
    @missing_default = File.join(@dir, "none.json")
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def write_json(hash, name = "key.json")
    path = File.join(@dir, name)
    File.write(path, JSON.generate(hash))
    path
  end

  def write_p8(name = "AuthKey_X.p8")
    path = File.join(@dir, name)
    File.write(path, PEM)
    path
  end

  def key_path(xcargs)
    parts = xcargs.shellsplit
    parts[parts.index("-authenticationKeyPath") + 1]
  end

  def args(env, &blk)
    AscSigningHelpers.with_xcodebuild_signing_args(env: env, default_json_path: @missing_default, &blk)
  end

  def test_no_credentials_falls_back_to_base_args
    got = args({}) { |x| x }
    assert_equal "-allowProvisioningUpdates", got
    assert_nil AscSigningHelpers.resolve_credentials(env: {}, default_json_path: @missing_default)
  end

  def test_env_filepath_builds_flags_and_escapes_spaces
    sub = File.join(@dir, "with space")
    FileUtils.mkdir_p(sub)
    p8 = File.join(sub, "AuthKey_K.p8")
    File.write(p8, PEM)
    got = args("ASC_KEY_ID" => "K", "ASC_ISSUER_ID" => "I", "ASC_KEY_FILEPATH" => p8) { |x| x }
    assert_includes got, "-allowProvisioningUpdates"
    assert_includes got, "-authenticationKeyPath #{Shellwords.escape(p8)}"
    assert_includes got, "-authenticationKeyID K"
    assert_includes got, "-authenticationKeyIssuerID I"
  end

  def test_env_filepath_expands_tilde
    Dir.mktmpdir do |home|
      File.write(File.join(home, "k.p8"), PEM)
      got = args("HOME" => home, "ASC_KEY_ID" => "K", "ASC_ISSUER_ID" => "I", "ASC_KEY_FILEPATH" => "~/k.p8") { |x| x }
      assert_includes got, File.join(File.expand_path(home), "k.p8").shellescape
    end
  end

  def test_env_filepath_missing_raises
    assert_raises(AscSigningHelpers::Error) do
      args("ASC_KEY_ID" => "K", "ASC_ISSUER_ID" => "I", "ASC_KEY_FILEPATH" => File.join(@dir, "nope.p8")) { |x| x }
    end
  end

  def test_env_content_raw_and_base64_write_0600_temp_and_cleanup
    [PEM, Base64.strict_encode64(PEM)].each do |content|
      seen = nil
      args("ASC_KEY_ID" => "K", "ASC_ISSUER_ID" => "I", "ASC_KEY_CONTENT" => content) do |x|
        seen = key_path(x)
        assert File.exist?(seen)
        assert_equal "600", format("%o", File.stat(seen).mode & 0o777)
        assert_equal PEM, File.read(seen)
      end
      refute File.exist?(seen)
    end
  end

  def test_temp_file_removed_when_block_raises
    seen = nil
    assert_raises(RuntimeError) do
      args("ASC_KEY_ID" => "K", "ASC_ISSUER_ID" => "I", "ASC_KEY_CONTENT" => PEM) do |x|
        seen = key_path(x)
        raise "boom"
      end
    end
    refute File.exist?(seen)
  end

  def test_json_with_key_filepath
    p8 = write_p8
    json = write_json("key_id" => "JK", "issuer_id" => "JI", "key_filepath" => p8)
    got = args("ASC_API_KEY_JSON_PATH" => json) { |x| x }
    assert_includes got, "-authenticationKeyID JK"
    assert_includes got, "-authenticationKeyIssuerID JI"
    assert_includes got, Shellwords.escape(p8)
  end

  def test_json_inline_key_raw_and_base64_with_cleanup
    [[PEM, nil], [Base64.strict_encode64(PEM), true]].each do |key, b64|
      h = { "key_id" => "JK", "issuer_id" => "JI", "key" => key, "in_house" => false }
      h["is_key_content_base64"] = b64 unless b64.nil?
      json = write_json(h)
      seen = nil
      args("ASC_API_KEY_JSON_PATH" => json) do |x|
        seen = key_path(x)
        assert_equal PEM, File.read(seen)
        assert_equal "600", format("%o", File.stat(seen).mode & 0o777)
      end
      refute File.exist?(seen)
    end
  end

  def test_default_json_path_used_when_present
    json = write_json({ "key_id" => "DK", "issuer_id" => "DI", "key" => PEM }, "default.json")
    got = AscSigningHelpers.with_xcodebuild_signing_args(env: {}, default_json_path: json) { |x| x }
    assert_includes got, "-authenticationKeyID DK"
  end

  def test_env_beats_json
    json = write_json("key_id" => "JK", "issuer_id" => "JI", "key" => PEM)
    creds = AscSigningHelpers.resolve_credentials(
      env: { "ASC_KEY_ID" => "EK", "ASC_ISSUER_ID" => "EI", "ASC_KEY_CONTENT" => PEM, "ASC_API_KEY_JSON_PATH" => json },
      default_json_path: @missing_default
    )
    assert_equal "EK", creds[:key_id]
  end

  def test_explicit_json_path_missing_raises
    assert_raises(AscSigningHelpers::Error) do
      AscSigningHelpers.resolve_credentials(env: { "ASC_API_KEY_JSON_PATH" => File.join(@dir, "x.json") }, default_json_path: @missing_default)
    end
  end

  def test_json_missing_fields_raises
    json = write_json("key_id" => "JK")
    assert_raises(AscSigningHelpers::Error) do
      AscSigningHelpers.resolve_credentials(env: { "ASC_API_KEY_JSON_PATH" => json }, default_json_path: @missing_default)
    end
  end

  def test_build_params_filepath_and_content
    p8 = write_p8
    fp = AscSigningHelpers.build_asc_api_key_params(
      env: { "ASC_KEY_ID" => "K", "ASC_ISSUER_ID" => "I", "ASC_KEY_FILEPATH" => p8 }, default_json_path: @missing_default
    )
    assert_equal({ key_id: "K", issuer_id: "I", in_house: false, key_filepath: p8 }, fp)

    b64 = Base64.strict_encode64(PEM)
    cp = AscSigningHelpers.build_asc_api_key_params(
      env: { "ASC_KEY_ID" => "K", "ASC_ISSUER_ID" => "I", "ASC_KEY_CONTENT" => b64 }, default_json_path: @missing_default
    )
    assert_equal PEM, cp[:key_content]
    assert_equal false, cp[:is_key_content_base64]
  end

  def test_build_params_from_default_json_and_missing
    json = write_json("key_id" => "DK", "issuer_id" => "DI", "key" => PEM)
    got = AscSigningHelpers.build_asc_api_key_params(env: {}, default_json_path: json)
    assert_equal "DK", got[:key_id]
    assert_nil AscSigningHelpers.build_asc_api_key_params(env: {}, default_json_path: @missing_default)
  end

  def test_partial_env_raises_even_with_valid_json
    json = write_json("key_id" => "JK", "issuer_id" => "JI", "key" => PEM)
    err = assert_raises(AscSigningHelpers::Error) do
      AscSigningHelpers.resolve_credentials(env: { "ASC_KEY_ID" => "K", "ASC_API_KEY_JSON_PATH" => json }, default_json_path: @missing_default)
    end
    assert_includes err.message, "ASC_ISSUER_ID"
    assert_includes err.message, "ASC_KEY_FILEPATH"
    assert_raises(AscSigningHelpers::Error) do
      AscSigningHelpers.resolve_credentials(env: { "ASC_KEY_FILEPATH" => "/x.p8" }, default_json_path: @missing_default)
    end
  end

  def test_non_object_json_raises
    ["[]", "null", "42"].each do |body|
      path = File.join(@dir, "bad.json")
      File.write(path, body)
      err = assert_raises(AscSigningHelpers::Error) do
        AscSigningHelpers.resolve_credentials(env: { "ASC_API_KEY_JSON_PATH" => path }, default_json_path: @missing_default)
      end
      assert_includes err.message, "must be a JSON object"
    end
  end
end
