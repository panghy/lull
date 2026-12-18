require "minitest/autorun"
require_relative "widget_extension_verify"

class WidgetExtensionVerifyTest < Minitest::Test
  V = WidgetExtensionVerify
  BUNDLE = "baby.lull.app.widgets"
  CLEAN = { "com.apple.security.application-groups" => ["group.baby.lull.app"] }.freeze

  def test_clean_entitlements_pass
    assert_empty V.forbidden_entitlements(CLEAN, BUNDLE)
  end

  def test_the_extensions_own_keychain_group_is_allowed
    assert_empty V.forbidden_entitlements(CLEAN.merge("keychain-access-groups" => ["6947A73B2N.#{BUNDLE}"]), BUNDLE)
  end

  def test_healthkit_is_forbidden
    found = V.forbidden_entitlements(CLEAN.merge("com.apple.developer.healthkit" => true), BUNDLE)
    assert_includes found, "com.apple.developer.healthkit"
  end

  def test_icloud_and_ubiquity_are_forbidden
    found = V.forbidden_entitlements(CLEAN.merge("com.apple.developer.icloud-services" => ["CloudKit"],
                                                 "com.apple.developer.ubiquity-container-identifiers" => ["x"]), BUNDLE)
    assert_equal 2, found.size
  end

  def test_keychain_shared_with_the_app_is_forbidden
    found = V.forbidden_entitlements(CLEAN.merge("keychain-access-groups" => ["6947A73B2N.baby.lull.app"]), BUNDLE)
    assert_equal ['keychain-access-groups=["6947A73B2N.baby.lull.app"]'], found
  end

  def test_more_than_one_keychain_group_is_forbidden
    groups = ["6947A73B2N.#{BUNDLE}", "6947A73B2N.baby.lull.app"]
    refute_empty V.forbidden_entitlements(CLEAN.merge("keychain-access-groups" => groups), BUNDLE)
  end

  def test_any_other_app_group_is_forbidden
    found = V.forbidden_entitlements({ "com.apple.security.application-groups" => ["group.baby.lull.app", "group.baby.lull.app.watch"] }, BUNDLE)
    assert_equal ['com.apple.security.application-groups=["group.baby.lull.app", "group.baby.lull.app.watch"]'], found
  end

  def test_missing_app_group_is_forbidden
    refute_empty V.forbidden_entitlements({}, BUNDLE)
  end

  def test_manifest_with_no_tracking_and_no_collected_data_passes
    ok = { "NSPrivacyTracking" => false, "NSPrivacyTrackingDomains" => [], "NSPrivacyCollectedDataTypes" => [], "NSPrivacyAccessedAPITypes" => [] }
    assert_empty V.manifest_problems(ok)
  end

  def test_manifest_problems_are_all_reported
    bad = { "NSPrivacyTracking" => true, "NSPrivacyTrackingDomains" => ["x.com"], "NSPrivacyCollectedDataTypes" => [{ "a" => 1 }] }
    assert_equal 3, V.manifest_problems(bad).size
  end

  def test_verify_reports_a_missing_manifest
    Dir.mktmpdir do |dir|
      assert_match(/PrivacyInfo.xcprivacy missing/, V.manifest_error(dir, "PlugIns/LullWidgets.appex"))
    end
  end
end
