require "minitest/autorun"
require "base64"
require "json"
require "tmpdir"
require "fileutils"
require "zlib"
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

  def make_exec(dir, name)
    FileUtils.mkdir_p(dir)
    path = File.join(dir, name)
    File.write(path, "#!/bin/sh\nexit 0\n")
    File.chmod(0o755, path)
    path
  end

  def write_stored_zip(path, entries)
    body = "".b
    cd = "".b
    entries.each do |name, content|
      name_b = name.b
      data_b = content.b
      crc = Zlib.crc32(data_b)
      offset = body.bytesize
      body << ["PK\x03\x04", 20, 0, 0, 0, 0, crc, data_b.bytesize, data_b.bytesize, name_b.bytesize, 0].pack("a4vvvvvVVVvv")
      body << name_b
      body << data_b
      cd << ["PK\x01\x02", 20, 20, 0, 0, 0, 0, crc, data_b.bytesize, data_b.bytesize, name_b.bytesize, 0, 0, 0, 0, 0, offset].pack("a4vvvvvvVVVvvvvvVV")
      cd << name_b
    end
    cd_offset = body.bytesize
    eocd = ["PK\x05\x06", 0, 0, entries.size, entries.size, cd.bytesize, cd_offset, 0].pack("a4vvvvVVv")
    File.binwrite(path, body + cd + eocd)
    path
  end

  def xml_plist(entries)
    body = entries.map { |k, v| "<key>#{k}</key><string>#{v}</string>" }.join
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict>#{body}</dict></plist>"
  end

  # --- Item 1: with_system_rsync_first ---

  def test_with_system_rsync_first_shims_when_other_rsync_precedes_system
    sys_dir = File.join(@dir, "usr-bin")
    brew_dir = File.join(@dir, "brew-bin")
    sys_rsync = make_exec(sys_dir, "rsync")
    make_exec(brew_dir, "rsync")

    orig_path = "#{brew_dir}#{File::PATH_SEPARATOR}#{sys_dir}"
    env = { "PATH" => orig_path }
    seen_shim_dir = nil

    result = AscSigningHelpers.with_system_rsync_first(env: env, system_rsync: sys_rsync) do
      parts = env["PATH"].split(File::PATH_SEPARATOR)
      seen_shim_dir = parts.first
      refute_equal brew_dir, seen_shim_dir
      assert_equal [brew_dir, sys_dir], parts[1..]
      shimmed = File.join(seen_shim_dir, "rsync")
      assert File.symlink?(shimmed)
      assert_equal File.realpath(sys_rsync), File.realpath(shimmed)
      :build_ok
    end

    assert_equal :build_ok, result
    assert_equal orig_path, env["PATH"]
    refute Dir.exist?(seen_shim_dir)
  end

  def test_with_system_rsync_first_restores_path_and_cleans_shim_on_exception
    sys_dir = File.join(@dir, "usr-bin")
    brew_dir = File.join(@dir, "brew-bin")
    sys_rsync = make_exec(sys_dir, "rsync")
    make_exec(brew_dir, "rsync")

    orig_path = "#{brew_dir}#{File::PATH_SEPARATOR}#{sys_dir}"
    env = { "PATH" => orig_path }
    seen_shim_dir = nil

    assert_raises(RuntimeError) do
      AscSigningHelpers.with_system_rsync_first(env: env, system_rsync: sys_rsync) do
        seen_shim_dir = env["PATH"].split(File::PATH_SEPARATOR).first
        assert Dir.exist?(seen_shim_dir)
        raise "export failed"
      end
    end

    assert_equal orig_path, env["PATH"]
    refute Dir.exist?(seen_shim_dir)
  end

  def test_with_system_rsync_first_noop_when_already_first_or_symlinked
    sys_dir = File.join(@dir, "usr-bin")
    brew_dir = File.join(@dir, "brew-bin")
    alias_dir = File.join(@dir, "alias-bin")
    sys_rsync = make_exec(sys_dir, "rsync")
    make_exec(brew_dir, "rsync")
    FileUtils.mkdir_p(alias_dir)
    File.symlink(sys_rsync, File.join(alias_dir, "rsync"))

    direct_path = "#{sys_dir}#{File::PATH_SEPARATOR}#{brew_dir}"
    env1 = { "PATH" => direct_path }
    AscSigningHelpers.with_system_rsync_first(env: env1, system_rsync: sys_rsync) do
      assert_equal direct_path, env1["PATH"]
    end

    symlink_path = "#{alias_dir}#{File::PATH_SEPARATOR}#{brew_dir}"
    env2 = { "PATH" => symlink_path }
    AscSigningHelpers.with_system_rsync_first(env: env2, system_rsync: sys_rsync) do
      assert_equal symlink_path, env2["PATH"]
    end
  end

  def test_with_system_rsync_first_noop_when_system_rsync_missing_or_unusable
    brew_dir = File.join(@dir, "brew-bin")
    make_exec(brew_dir, "rsync")
    non_exec = File.join(@dir, "non-exec-rsync")
    File.write(non_exec, "not executable")
    File.chmod(0o644, non_exec)
    dir_as_rsync = File.join(@dir, "dir-rsync")
    FileUtils.mkdir_p(dir_as_rsync)

    [File.join(@dir, "missing", "rsync"), non_exec, dir_as_rsync, nil, ""].each do |candidate|
      env = { "PATH" => brew_dir }
      out = AscSigningHelpers.with_system_rsync_first(env: env, system_rsync: candidate) do
        assert_equal brew_dir, env["PATH"]
        :noop
      end
      assert_equal :noop, out
      assert_equal brew_dir, env["PATH"]
    end
  end

  def test_with_system_rsync_first_preserves_missing_nil_and_empty_path
    sys_dir = File.join(@dir, "usr-bin")
    sys_rsync = make_exec(sys_dir, "rsync")

    env_missing = {}
    shim_missing = nil
    AscSigningHelpers.with_system_rsync_first(env: env_missing, system_rsync: sys_rsync) do
      shim_missing = env_missing["PATH"]
      assert File.executable?(File.join(shim_missing, "rsync"))
    end
    refute env_missing.key?("PATH")
    refute Dir.exist?(shim_missing)

    env_nil = { "PATH" => nil }
    shim_nil = nil
    AscSigningHelpers.with_system_rsync_first(env: env_nil, system_rsync: sys_rsync) do
      shim_nil = env_nil["PATH"]
      assert File.executable?(File.join(shim_nil, "rsync"))
    end
    assert env_nil.key?("PATH")
    assert_nil env_nil["PATH"]
    refute Dir.exist?(shim_nil)

    env_empty = { "PATH" => "" }
    shim_empty = nil
    AscSigningHelpers.with_system_rsync_first(env: env_empty, system_rsync: sys_rsync) do
      shim_empty = env_empty["PATH"]
      assert File.executable?(File.join(shim_empty, "rsync"))
    end
    assert_equal "", env_empty["PATH"]
    refute Dir.exist?(shim_empty)
  end

  # --- Item 2: harmless_altool_resume_error? + ipa_bundle_versions + UI capture ---

  def test_harmless_altool_resume_error_accepts_sole_resume_error_after_upload_succeeded
    raw_altool = <<~LOG
      2026-12-16 11:26:50.100  INFO: Uploading Lull.ipa
      2026-12-16 11:27:15.456  ERROR: [ContentDelivery.Uploader.600001234] The file couldn't be opened because it doesn't exist (CDUploaderStateInfoResumeFilePath=/tmp/resume.plist)
      UPLOAD SUCCEEDED with no errors
      Delivery UUID: 11111111-2222-3333-4444-555555555555
    LOG
    assert AscSigningHelpers.harmless_altool_resume_error?(raw_altool)

    fastlane_wrapped = <<~LOG
      [altool] 2026-12-16 11:27:15.456  ERROR: [ContentDelivery.Uploader] CDUploaderStateInfoResumeFilePath: file doesn't exist
      [altool] UPLOAD SUCCEEDED with no errors
      [altool] Delivery UUID: 11111111-2222-3333-4444-555555555555
      Error uploading ipa file:
       [Application Loader Error Output]: [ContentDelivery.Uploader] CDUploaderStateInfoResumeFilePath: file doesn't exist
    LOG
    assert AscSigningHelpers.harmless_altool_resume_error?(fastlane_wrapped)

    ansi_and_space_level = [
      "\e[31m[altool] 2026-12-16 11:27:15 ERROR [ContentDelivery] CDUploaderStateInfoResumeFilePath file doesn't exist\e[0m",
      "\e[32m[altool] UPLOAD SUCCEEDED with no errors\e[0m"
    ]
    assert AscSigningHelpers.harmless_altool_resume_error?(ansi_and_space_level)
  end

  def test_harmless_altool_resume_error_fails_closed_without_upload_succeeded_or_resume_key
    refute AscSigningHelpers.harmless_altool_resume_error?(nil)
    refute AscSigningHelpers.harmless_altool_resume_error?("")
    refute AscSigningHelpers.harmless_altool_resume_error?("UPLOAD SUCCEEDED with no errors\n")
    refute AscSigningHelpers.harmless_altool_resume_error?(
      "ERROR: CDUploaderStateInfoResumeFilePath file doesn't exist\n"
    )
    refute AscSigningHelpers.harmless_altool_resume_error?(
      "ERROR: UPLOAD SUCCEEDED CDUploaderStateInfoResumeFilePath\n"
    )
  end

  def test_harmless_altool_resume_error_fails_closed_on_real_upload_errors
    real_errors = [
      "ERROR: Unable to authenticate with App Store Connect\n",
      "ERROR: [ContentDelivery.Uploader.102BA2C00] The provided entity includes an attribute with a value that has already been used (-19209)\n",
      "[Transporter Error Output]: Asset validation failed: Invalid IPA\n",
      "Error: Missing provisioning profile for bundle identifier\n",
      "ERROR: Network connection timed out\n"
    ]
    real_errors.each do |log|
      refute AscSigningHelpers.harmless_altool_resume_error?(log), "must fail closed on: #{log}"
    end
  end

  def test_harmless_altool_resume_error_fails_closed_on_mixed_resume_and_other_error
    mixed_cases = [
      <<~LOG,
        ERROR: CDUploaderStateInfoResumeFilePath file doesn't exist
        ERROR: Asset validation failed (90189)
        UPLOAD SUCCEEDED with no errors
      LOG
      <<~LOG,
        [altool] ERROR: CDUploaderStateInfoResumeFilePath file doesn't exist
        [altool] UPLOAD SUCCEEDED with no errors
        [Transporter Error Output]: Connection reset by peer
      LOG
      <<~LOG,
        [altool] ERROR: CDUploaderStateInfoResumeFilePath file doesn't exist
        [altool] UPLOAD SUCCEEDED with no errors
        Error uploading ipa file:
         [Application Loader Error Output]: CDUploaderStateInfoResumeFilePath file doesn't exist
         [Application Loader Error Output]: The call to the altool completed with a non-zero exit status: 1. This indicates a failure.
      LOG
      <<~LOG
        [altool] ERROR: CDUploaderStateInfoResumeFilePath file doesn't exist
        [altool] UPLOAD SUCCEEDED with no errors
        Error: Invalid code signature
      LOG
    ]
    mixed_cases.each do |log|
      refute AscSigningHelpers.harmless_altool_resume_error?(log), "must fail closed on mixed log: #{log}"
    end
  end

  def test_ipa_bundle_versions_reads_main_app_info_plist_ignoring_extensions
    ipa = write_stored_zip(
      File.join(@dir, "Lull.ipa"),
      [
        ["Payload/Lull.app/PlugIns/Widget.appex/Info.plist", xml_plist("CFBundleShortVersionString" => "9.9", "CFBundleVersion" => "999")],
        ["Payload/Lull.app/Info.plist", xml_plist("CFBundleIdentifier" => "baby.lull.app", "CFBundleShortVersionString" => "1.0", "CFBundleVersion" => "2612161122")]
      ]
    )

    got = AscSigningHelpers.ipa_bundle_versions(ipa)
    assert_equal({ app_version: "1.0", build_number: "2612161122" }, got)
  end

  def test_ipa_bundle_versions_raises_on_missing_or_incomplete_ipa
    assert_raises(AscSigningHelpers::Error) do
      AscSigningHelpers.ipa_bundle_versions(File.join(@dir, "nope.ipa"))
    end

    no_plist_ipa = write_stored_zip(File.join(@dir, "empty.ipa"), [["Payload/README.txt", "hi"]])
    assert_raises(AscSigningHelpers::Error) do
      AscSigningHelpers.ipa_bundle_versions(no_plist_ipa)
    end

    missing_build_ipa = write_stored_zip(
      File.join(@dir, "missing-build.ipa"),
      [["Payload/Lull.app/Info.plist", xml_plist("CFBundleShortVersionString" => "1.0")]]
    )
    assert_raises(AscSigningHelpers::Error) do
      AscSigningHelpers.ipa_bundle_versions(missing_build_ipa)
    end
  end

  def test_with_captured_ui_output_records_forwards_and_restores_on_exception
    recorded_downstream = []
    orig_ui = Object.new
    orig_ui.define_singleton_method(:important) { |msg| recorded_downstream << [:important, msg] }
    orig_ui.define_singleton_method(:error) { |msg| recorded_downstream << [:error, msg] }

    fake_ui_class = Class.new do
      class << self
        attr_accessor :ui_object
      end
    end
    fake_ui_class.ui_object = orig_ui

    captured_ref = nil
    assert_raises(RuntimeError) do
      AscSigningHelpers.with_captured_ui_output(ui_class: fake_ui_class) do |lines|
        captured_ref = lines
        fake_ui_class.ui_object.important("[altool] UPLOAD SUCCEEDED with no errors")
        fake_ui_class.ui_object.error("boom detail")
        raise "upload failed"
      end
    end

    assert_same orig_ui, fake_ui_class.ui_object
    assert_equal ["[altool] UPLOAD SUCCEEDED with no errors", "boom detail"], captured_ref
    assert_equal [[:important, "[altool] UPLOAD SUCCEEDED with no errors"], [:error, "boom detail"]], recorded_downstream
  end

  # --- Item 3: redact_signing_args & with_redacted_gym_output ---

  def test_redact_signing_args_masks_escaped_spaces_and_ids_preserving_other_flags
    raw = [
      "-allowProvisioningUpdates",
      "-authenticationKeyPath", Shellwords.escape("/Users/clement/My Keys/AuthKey_ABC1234567.p8"),
      "-authenticationKeyID", "ABC1234567",
      "-authenticationKeyIssuerID", "11111111-2222-3333-4444-555555555555",
      "CODE_SIGN_STYLE=Automatic"
    ].join(" ")

    redacted = AscSigningHelpers.redact_signing_args(raw)
    assert_equal(
      "-allowProvisioningUpdates -authenticationKeyPath [REDACTED] -authenticationKeyID [REDACTED] -authenticationKeyIssuerID [REDACTED] CODE_SIGN_STYLE=Automatic",
      redacted
    )
    refute_includes redacted, "ABC1234567"
    refute_includes redacted, "11111111-2222-3333-4444-555555555555"
    refute_includes redacted, "My Keys"
    refute_includes redacted, ".p8"
  end

  def test_redact_signing_args_handles_quotes_equals_nil_and_plain_args
    quoted = "-allowProvisioningUpdates -authenticationKeyPath '/tmp/with space/key.p8' -authenticationKeyID=\"SECRETKEY\" -authenticationKeyIssuerID=ISSUER-UUID -scheme Lull"
    redacted = AscSigningHelpers.redact_signing_args(quoted)
    assert_equal(
      "-allowProvisioningUpdates -authenticationKeyPath [REDACTED] -authenticationKeyID=[REDACTED] -authenticationKeyIssuerID=[REDACTED] -scheme Lull",
      redacted
    )
    assert_equal "-allowProvisioningUpdates", AscSigningHelpers.redact_signing_args("-allowProvisioningUpdates")
    assert_nil AscSigningHelpers.redact_signing_args(nil)
    assert_equal 42, AscSigningHelpers.redact_signing_args(42)
  end

  def test_with_redacted_gym_output_redacts_print_table_and_ui_and_restores
    raw_xcargs = "-allowProvisioningUpdates -authenticationKeyPath /tmp/key\\ file.p8 -authenticationKeyID KEY123 -authenticationKeyIssuerID ISS-456"

    fake_pt = Class.new do
      class << self
        def collect_rows(options: nil, **)
          options.map { |k, v| [k.to_s, v] }
        end

        def transform_output(rows, transform: :newline)
          rows
        end
      end
    end

    ui_log = []
    orig_ui = Object.new
    orig_ui.define_singleton_method(:command) { |msg| ui_log << [:command, msg] }
    orig_ui.define_singleton_method(:message) { |msg| ui_log << [:message, msg] }

    fake_ui_class = Class.new do
      class << self
        attr_accessor :ui_object
      end
    end
    fake_ui_class.ui_object = orig_ui

    options_hash = { scheme: "Lull", xcargs: raw_xcargs }
    seen_rows = nil
    seen_transformed = nil

    AscSigningHelpers.with_redacted_gym_output(print_table: fake_pt, ui_class: fake_ui_class) do
      seen_rows = fake_pt.collect_rows(options: options_hash)
      seen_transformed = fake_pt.transform_output([[raw_xcargs, ""]])
      fake_ui_class.ui_object.command("xcodebuild -scheme Lull #{raw_xcargs}")
      fake_ui_class.ui_object.message("Building Lull")
    end

    # Original options hash passed to xcodebuild must remain unmutated.
    assert_equal raw_xcargs, options_hash[:xcargs]

    xcargs_row = seen_rows.find { |k, _| k == "xcargs" }
    assert_equal "-allowProvisioningUpdates -authenticationKeyPath [REDACTED] -authenticationKeyID [REDACTED] -authenticationKeyIssuerID [REDACTED]", xcargs_row[1]
    assert_equal ["scheme", "Lull"], seen_rows.find { |k, _| k == "scheme" }
    refute_includes seen_transformed[0][0], "KEY123"
    refute_includes seen_transformed[0][0], "ISS-456"
    refute_includes ui_log[0][1], "KEY123"
    refute_includes ui_log[0][1], "ISS-456"
    assert_includes ui_log[0][1], "-allowProvisioningUpdates"
    assert_equal [:message, "Building Lull"], ui_log[1]

    # Restored after block ends (and also on exception).
    assert_same orig_ui, fake_ui_class.ui_object
    after_rows = fake_pt.collect_rows(options: options_hash)
    assert_equal raw_xcargs, after_rows.find { |k, _| k == "xcargs" }[1]

    assert_raises(RuntimeError) do
      AscSigningHelpers.with_redacted_gym_output(print_table: fake_pt, ui_class: fake_ui_class) do
        raise "gym exploded"
      end
    end
    assert_same orig_ui, fake_ui_class.ui_object
    after_err_rows = fake_pt.collect_rows(options: options_hash)
    assert_equal raw_xcargs, after_err_rows.find { |k, _| k == "xcargs" }[1]
  end

  # --- Item 5: beta_distribution_flags ---

  def test_beta_distribution_flags_defaults_external_and_review_when_waiting_with_groups
    got = AscSigningHelpers.beta_distribution_flags(
      options: {},
      env: {},
      wait_processing: true,
      groups: ["Family"]
    )
    assert_equal({ distribute_external: true, submit_beta_review: true }, got)
  end

  def test_beta_distribution_flags_respects_explicit_options_and_env_precedence
    explicit_false = AscSigningHelpers.beta_distribution_flags(
      options: { distribute_external: false },
      env: {},
      wait_processing: true,
      groups: ["Family"]
    )
    assert_equal({ distribute_external: false, submit_beta_review: false }, explicit_false)

    env_false = AscSigningHelpers.beta_distribution_flags(
      options: {},
      env: { "TESTFLIGHT_DISTRIBUTE_EXTERNAL" => "false" },
      wait_processing: true,
      groups: ["Family"]
    )
    assert_equal({ distribute_external: false, submit_beta_review: false }, env_false)

    opt_beats_env = AscSigningHelpers.beta_distribution_flags(
      options: { distribute_external: true },
      env: { "TESTFLIGHT_DISTRIBUTE_EXTERNAL" => "false" },
      wait_processing: true,
      groups: ["Family"]
    )
    assert_equal({ distribute_external: true, submit_beta_review: true }, opt_beats_env)

    review_opt_false = AscSigningHelpers.beta_distribution_flags(
      options: { distribute_external: true, submit_beta_review: false },
      env: {},
      wait_processing: true,
      groups: ["Family"]
    )
    assert_equal({ distribute_external: true, submit_beta_review: false }, review_opt_false)

    review_env_false = AscSigningHelpers.beta_distribution_flags(
      options: {},
      env: { "TESTFLIGHT_SUBMIT_BETA_REVIEW" => "0" },
      wait_processing: true,
      groups: ["Family"]
    )
    assert_equal({ distribute_external: true, submit_beta_review: false }, review_env_false)
  end

  def test_beta_distribution_flags_disables_default_when_not_waiting_or_groups_empty
    no_wait = AscSigningHelpers.beta_distribution_flags(
      options: {},
      env: {},
      wait_processing: false,
      groups: ["Family"]
    )
    assert_equal({ distribute_external: false, submit_beta_review: false }, no_wait)

    empty_groups = AscSigningHelpers.beta_distribution_flags(
      options: {},
      env: {},
      wait_processing: true,
      groups: []
    )
    assert_equal({ distribute_external: false, submit_beta_review: false }, empty_groups)

    blank_env_falls_back = AscSigningHelpers.beta_distribution_flags(
      options: {},
      env: { "TESTFLIGHT_DISTRIBUTE_EXTERNAL" => "   ", "TESTFLIGHT_SUBMIT_BETA_REVIEW" => "" },
      wait_processing: true,
      groups: ["Family"]
    )
    assert_equal({ distribute_external: true, submit_beta_review: true }, blank_env_falls_back)
  end

  def test_ui_proxies_delegate_select_via_send_instead_of_kernel_select
    calls = []
    target = Object.new
    target.define_singleton_method(:select) do |prompt, choices|
      calls << [prompt, choices]
      choices.first
    end

    redacting_proxy = AscSigningHelpers::RedactingUIProxy.new(target) { |s| AscSigningHelpers.redact_signing_args(s) }
    capturing_proxy = AscSigningHelpers::CapturingUIProxy.new(target)

    # FastlaneCore::UI.method_missing dispatches via ui_object.send(method_sym, *args).
    assert_equal "a", redacting_proxy.send(:select, "Pick one", ["a", "b"])
    assert_equal "a", capturing_proxy.send(:select, "Pick two", ["a", "b"])
    assert_equal [["Pick one", ["a", "b"]], ["Pick two", ["a", "b"]]], calls
  end

  def test_ipa_bundle_versions_parses_binary_plist_with_data_and_date_keys
    py = <<~'PY'
      import datetime, plistlib, sys
      data = {
          "CFBundleIdentifier": "baby.lull.app",
          "CFBundleShortVersionString": "1.0",
          "CFBundleVersion": "2612161122",
          "BinaryBlob": b"\x00\x01\x02\xff",
          "BuildTimestamp": datetime.datetime(2026, 12, 16, 12, 0, 0),
      }
      sys.stdout.buffer.write(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))
    PY
    bplist, err, status = Open3.capture3("python3", "-c", py, binmode: true)
    assert status.success?, "python3 failed to generate binary plist: #{err}"
    assert bplist.b.start_with?("bplist".b)

    ipa = write_stored_zip(File.join(@dir, "Lull-bplist.ipa"), [["Payload/Lull.app/Info.plist", bplist]])
    assert_equal({ app_version: "1.0", build_number: "2612161122" }, AscSigningHelpers.ipa_bundle_versions(ipa))
  end

  # --- LUL-178: with_space_free_tmpdir ---

  def with_temp_space_free_root
    root = Dir.mktmpdir("lull-tmpdir-test-", "/tmp")
    yield root
  ensure
    FileUtils.rm_rf(root) if root
  end

  def test_with_space_free_tmpdir_sets_scratch_dir_under_darwin_tmp_dir_restores_and_cleans_up
    with_temp_space_free_root do |root|
      darwin_dir = File.join(root, "darwin-t")
      FileUtils.mkdir_p(darwin_dir)

      original_tmpdir = "/var/tmp/My Workspace/tmp with spaces"
      env = { "TMPDIR" => original_tmpdir }
      seen_tmpdir = nil
      yielded_tmpdir = nil

      result = AscSigningHelpers.with_space_free_tmpdir(env: env, darwin_tmp_dir: "#{darwin_dir}/\n") do |dir|
        yielded_tmpdir = dir
        seen_tmpdir = env["TMPDIR"]
        assert_equal seen_tmpdir, yielded_tmpdir
        assert Dir.exist?(seen_tmpdir)
        refute_match(/\s/, seen_tmpdir)
        assert_equal File.realpath(darwin_dir), File.realpath(File.dirname(seen_tmpdir))
        assert File.basename(seen_tmpdir).start_with?("lull-altool-")
        :upload_ok
      end

      assert_equal :upload_ok, result
      assert_equal original_tmpdir, env["TMPDIR"]
      refute Dir.exist?(seen_tmpdir)
    end
  end

  def test_with_space_free_tmpdir_restores_and_cleans_up_when_block_raises
    with_temp_space_free_root do |root|
      darwin_dir = File.join(root, "darwin-t")
      FileUtils.mkdir_p(darwin_dir)

      original_tmpdir = "/var/folders/with space/T"
      env = { "TMPDIR" => original_tmpdir }
      seen_tmpdir = nil

      err = assert_raises(RuntimeError) do
        AscSigningHelpers.with_space_free_tmpdir(env: env, darwin_tmp_dir: darwin_dir) do
          seen_tmpdir = env["TMPDIR"]
          assert Dir.exist?(seen_tmpdir)
          refute_match(/\s/, seen_tmpdir)
          raise "altool upload failed"
        end
      end

      assert_equal "altool upload failed", err.message
      assert_equal original_tmpdir, env["TMPDIR"]
      refute Dir.exist?(seen_tmpdir)
    end
  end

  def test_with_space_free_tmpdir_deletes_tmpdir_key_when_originally_unset
    with_temp_space_free_root do |root|
      darwin_dir = File.join(root, "darwin-t")
      FileUtils.mkdir_p(darwin_dir)

      env = {}
      seen_tmpdir = nil

      AscSigningHelpers.with_space_free_tmpdir(env: env, darwin_tmp_dir: darwin_dir) do
        seen_tmpdir = env["TMPDIR"]
        assert Dir.exist?(seen_tmpdir)
        refute_match(/\s/, seen_tmpdir)
      end

      refute env.key?("TMPDIR")
      refute Dir.exist?(seen_tmpdir)

      env_raise = {}
      seen_on_raise = nil
      assert_raises(RuntimeError) do
        AscSigningHelpers.with_space_free_tmpdir(env: env_raise, darwin_tmp_dir: darwin_dir) do
          seen_on_raise = env_raise["TMPDIR"]
          assert Dir.exist?(seen_on_raise)
          raise "boom"
        end
      end

      refute env_raise.key?("TMPDIR")
      refute Dir.exist?(seen_on_raise)
    end
  end

  def test_with_space_free_tmpdir_uses_getconf_runner_and_falls_back_cleanly
    with_temp_space_free_root do |root|
      darwin_dir = File.join(root, "darwin-t")
      fallback_dir = File.join(root, "fallback-t")
      spaced_dir = File.join(root, "has spaces")
      FileUtils.mkdir_p(darwin_dir)
      FileUtils.mkdir_p(fallback_dir)
      FileUtils.mkdir_p(spaced_dir)

      ok_status = Object.new.tap { |s| s.define_singleton_method(:success?) { true } }
      fail_status = Object.new.tap { |s| s.define_singleton_method(:success?) { false } }

      # 1. Uses getconf DARWIN_USER_TEMP_DIR output when valid and space-free.
      calls = []
      env = { "TMPDIR" => spaced_dir }
      seen_from_getconf = nil
      AscSigningHelpers.with_space_free_tmpdir(
        env: env,
        fallback_dir: fallback_dir,
        command_runner: ->(*cmd) { calls << cmd; ["#{darwin_dir}/\n", "", ok_status] }
      ) do
        seen_from_getconf = env["TMPDIR"]
        assert_equal File.realpath(darwin_dir), File.realpath(File.dirname(seen_from_getconf))
        refute_match(/\s/, seen_from_getconf)
      end
      assert_equal [["getconf", "DARWIN_USER_TEMP_DIR"]], calls
      assert_equal spaced_dir, env["TMPDIR"]
      refute Dir.exist?(seen_from_getconf)

      # 2. Falls back to space-free fallback_dir when getconf fails, is empty, raises ENOENT, or returns a path with spaces.
      fallback_runners = [
        ->(*_cmd) { ["", "getconf: Unrecognized variable", fail_status] },
        ->(*_cmd) { ["   \n", "", ok_status] },
        ->(*_cmd) { raise Errno::ENOENT, "No such file or directory - getconf" },
        ->(*_cmd) { ["#{spaced_dir}\n", "", ok_status] },
        ->(*_cmd) { [File.join(root, "does-not-exist"), "", ok_status] }
      ]

      fallback_runners.each do |runner|
        env_fb = { "TMPDIR" => spaced_dir }
        seen_fb = nil
        AscSigningHelpers.with_space_free_tmpdir(
          env: env_fb,
          fallback_dir: fallback_dir,
          command_runner: runner
        ) do
          seen_fb = env_fb["TMPDIR"]
          assert Dir.exist?(seen_fb)
          refute_match(/\s/, seen_fb)
          assert_equal File.realpath(fallback_dir), File.realpath(File.dirname(seen_fb))
        end
        assert_equal spaced_dir, env_fb["TMPDIR"]
        refute Dir.exist?(seen_fb)
      end

      # 3. Raises a clear AscSigningHelpers::Error instead of passing a space-containing TMPDIR when both primary and fallback fail.
      env_err = { "TMPDIR" => spaced_dir }
      err = assert_raises(AscSigningHelpers::Error) do
        AscSigningHelpers.with_space_free_tmpdir(
          env: env_err,
          fallback_dir: spaced_dir,
          command_runner: ->(*_cmd) { ["#{spaced_dir}\n", "", ok_status] }
        ) do
          flunk "block must not execute when no space-free temp dir is available"
        end
      end
      assert_includes err.message, "space-free"
      assert_equal spaced_dir, env_err["TMPDIR"]

      # 4. Rejects a whitespace-containing prefix, cleans up any created scratch dir, and leaves TMPDIR untouched.
      env_bad_prefix = { "TMPDIR" => spaced_dir }
      before_entries = Dir.children(darwin_dir).sort
      assert_raises(AscSigningHelpers::Error) do
        AscSigningHelpers.with_space_free_tmpdir(
          env: env_bad_prefix,
          darwin_tmp_dir: darwin_dir,
          prefix: "lull bad prefix-"
        ) do
          flunk "block must not execute when scratch dir contains whitespace"
        end
      end
      assert_equal spaced_dir, env_bad_prefix["TMPDIR"]
      assert_equal before_entries, Dir.children(darwin_dir).sort
    end
  end

  def test_fastfile_run_altool_upload_with_resume_recovery_uses_space_free_tmpdir
    fastfile = File.read(File.expand_path("Fastfile", __dir__))

    helper_match = fastfile.match(/^def run_altool_upload_with_resume_recovery\b(.*?)^end$/m)
    assert helper_match, "Fastfile must define run_altool_upload_with_resume_recovery"
    helper_body = helper_match[1]
    assert_includes helper_body, "AscSigningHelpers.with_space_free_tmpdir"
    assert_includes helper_body, "AscSigningHelpers.with_captured_ui_output"
    assert_includes helper_body, "AscSigningHelpers.harmless_altool_resume_error?"

    beta_match = fastfile.match(/^  lane :beta\b(.*?)^  end$/m)
    assert beta_match, "Fastfile must define lane :beta"
    assert_includes beta_match[1], "run_altool_upload_with_resume_recovery"

    release_match = fastfile.match(/^  lane :release\b(.*?)^  end$/m)
    assert release_match, "Fastfile must define lane :release"
    assert_includes release_match[1], "run_altool_upload_with_resume_recovery"
  end
end
