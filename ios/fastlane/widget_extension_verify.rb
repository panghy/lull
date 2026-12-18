require "json"
require "open3"
require "tmpdir"

# What the signed Home Screen / Lock Screen widget extension (LUL-10, PlugIns/LullWidgets.appex) must and must not carry. Pure checks, so a
# unit test can run them without an IPA; the Fastfile reads the real files and entitlements and hands them here.
module WidgetExtensionVerify
  APP_GROUP = "group.baby.lull.app".freeze
  TEAM = "6947A73B2N".freeze

  # The entitlement problems of the extension: no HealthKit, no iCloud, no Keychain shared with another app, and no App Group but the one.
  def self.forbidden_entitlements(entitlements, bundle_id)
    found = entitlements.keys.select do |key|
      key.start_with?("com.apple.developer.healthkit") || key.start_with?("com.apple.developer.icloud-") ||
        key.start_with?("com.apple.developer.ubiquity")
    end
    groups = Array(entitlements["keychain-access-groups"])
    found << "keychain-access-groups=#{groups.inspect}" unless groups.empty? || groups == ["#{TEAM}.#{bundle_id}"]
    app_groups = entitlements["com.apple.security.application-groups"]
    found << "com.apple.security.application-groups=#{app_groups.inspect}" unless app_groups == [APP_GROUP]
    found
  end

  # What the extension's privacy manifest may say: no tracking, no tracking domains, no collected data (it only reads what the app wrote).
  def self.manifest_problems(plist)
    problems = []
    problems << "NSPrivacyTracking must be false" unless plist["NSPrivacyTracking"] == false
    problems << "NSPrivacyTrackingDomains must be empty" unless plist["NSPrivacyTrackingDomains"] == []
    problems << "NSPrivacyCollectedDataTypes must be empty" unless plist["NSPrivacyCollectedDataTypes"] == []
    problems
  end

  # The error for a bundle with no readable privacy manifest, or nil.
  def self.manifest_error(bundle_path, name)
    manifest = File.join(bundle_path, "PrivacyInfo.xcprivacy")
    return "#{name}/PrivacyInfo.xcprivacy missing" unless File.exist?(manifest)
    _, err, status = Open3.capture3("plutil", "-lint", manifest)
    return "#{name}/PrivacyInfo.xcprivacy failed plutil -lint: #{err}" unless status.success?
    nil
  end
end
