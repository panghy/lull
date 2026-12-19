#!/usr/bin/env bash
# Tests for check-fastlane.sh. Run: scripts/check-fastlane.test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

seed_valid() {
  local root="$1"
  mkdir -p "$root/fastlane/metadata/en-US" "$root/fastlane/metadata/review_information" "$root/Lull/Resources"
  cat >"$root/Lull/Resources/PrivacyInfo.xcprivacy" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>NSPrivacyTracking</key>
	<false/>
	<key>NSPrivacyTrackingDomains</key>
	<array/>
	<key>NSPrivacyCollectedDataTypes</key>
	<array>
		<dict>
			<key>NSPrivacyCollectedDataType</key>
			<string>NSPrivacyCollectedDataTypeName</string>
			<key>NSPrivacyCollectedDataTypeLinked</key>
			<true/>
			<key>NSPrivacyCollectedDataTypeTracking</key>
			<false/>
			<key>NSPrivacyCollectedDataTypePurposes</key>
			<array>
				<string>NSPrivacyCollectedDataTypePurposeAppFunctionality</string>
			</array>
		</dict>
		<dict>
			<key>NSPrivacyCollectedDataType</key>
			<string>NSPrivacyCollectedDataTypeUserID</string>
			<key>NSPrivacyCollectedDataTypeLinked</key>
			<true/>
			<key>NSPrivacyCollectedDataTypeTracking</key>
			<false/>
			<key>NSPrivacyCollectedDataTypePurposes</key>
			<array>
				<string>NSPrivacyCollectedDataTypePurposeAppFunctionality</string>
			</array>
		</dict>
		<dict>
			<key>NSPrivacyCollectedDataType</key>
			<string>NSPrivacyCollectedDataTypePurchaseHistory</string>
			<key>NSPrivacyCollectedDataTypeLinked</key>
			<true/>
			<key>NSPrivacyCollectedDataTypeTracking</key>
			<false/>
			<key>NSPrivacyCollectedDataTypePurposes</key>
			<array>
				<string>NSPrivacyCollectedDataTypePurposeAppFunctionality</string>
			</array>
		</dict>
		<dict>
			<key>NSPrivacyCollectedDataType</key>
			<string>NSPrivacyCollectedDataTypeOtherUserContent</string>
			<key>NSPrivacyCollectedDataTypeLinked</key>
			<true/>
			<key>NSPrivacyCollectedDataTypeTracking</key>
			<false/>
			<key>NSPrivacyCollectedDataTypePurposes</key>
			<array>
				<string>NSPrivacyCollectedDataTypePurposeAppFunctionality</string>
			</array>
		</dict>
		<dict>
			<key>NSPrivacyCollectedDataType</key>
			<string>NSPrivacyCollectedDataTypeDeviceID</string>
			<key>NSPrivacyCollectedDataTypeLinked</key>
			<true/>
			<key>NSPrivacyCollectedDataTypeTracking</key>
			<false/>
			<key>NSPrivacyCollectedDataTypePurposes</key>
			<array>
				<string>NSPrivacyCollectedDataTypePurposeAppFunctionality</string>
			</array>
		</dict>
		<dict>
			<key>NSPrivacyCollectedDataType</key>
			<string>NSPrivacyCollectedDataTypeProductInteraction</string>
			<key>NSPrivacyCollectedDataTypeLinked</key>
			<false/>
			<key>NSPrivacyCollectedDataTypeTracking</key>
			<false/>
			<key>NSPrivacyCollectedDataTypePurposes</key>
			<array>
				<string>NSPrivacyCollectedDataTypePurposeAnalytics</string>
			</array>
		</dict>
	</array>
	<key>NSPrivacyAccessedAPITypes</key>
	<array/>
</dict>
</plist>
EOF
  cat >"$root/Gemfile" <<'EOF'
source "https://rubygems.org"
gem "fastlane", "~> 2.228"
EOF
  cat >"$root/fastlane/Appfile" <<'EOF'
app_identifier("baby.lull.app")
team_id("6947A73B2N")
EOF
  cat >"$root/fastlane/Deliverfile" <<'EOF'
app_identifier("baby.lull.app")
submit_for_review(false)
EOF
  cat >"$root/fastlane/Fastfile" <<'EOF'
default_platform(:ios)
platform :ios do
  lane :validate do
    UI.message("ok")
  end
end
EOF
  cat >"$root/fastlane/screenshot_helpers.rb" <<'EOF'
module ScreenshotHelpers
end
EOF
  cat >"$root/fastlane/asc_signing_helpers.rb" <<'EOF'
module AscSigningHelpers
end
EOF
  cat >"$root/fastlane/widget_extension_verify.rb" <<'EOF'
module WidgetExtensionVerify
end
EOF
  printf '2026 Clement Pang\n' >"$root/fastlane/metadata/copyright.txt"
  printf 'LIFESTYLE\n' >"$root/fastlane/metadata/primary_category.txt"
  printf 'UTILITIES\n' >"$root/fastlane/metadata/secondary_category.txt"
  printf 'Lull: Nap Planner\n' >"$root/fastlane/metadata/en-US/name.txt"
  printf 'Restful nights & calm days\n' >"$root/fastlane/metadata/en-US/subtitle.txt"
  printf 'baby,sleep,nap,tracker\n' >"$root/fastlane/metadata/en-US/keywords.txt"
  printf 'Calm baby sleep tracker.\n' >"$root/fastlane/metadata/en-US/promotional_text.txt"
  printf 'Full description of Lull.\n' >"$root/fastlane/metadata/en-US/description.txt"
  printf 'Initial release.\n' >"$root/fastlane/metadata/en-US/release_notes.txt"
  printf 'https://lull.family\n' >"$root/fastlane/metadata/en-US/marketing_url.txt"
  printf 'https://lull.family/support\n' >"$root/fastlane/metadata/en-US/support_url.txt"
  printf 'https://lull.family/privacy\n' >"$root/fastlane/metadata/en-US/privacy_url.txt"
  printf 'Clement\n' >"$root/fastlane/metadata/review_information/first_name.txt"
  printf 'Pang\n' >"$root/fastlane/metadata/review_information/last_name.txt"
  printf 'hello@lull.family\n' >"$root/fastlane/metadata/review_information/email_address.txt"
  printf 'Sign in with Apple to test.\n' >"$root/fastlane/metadata/review_information/notes.txt"
}

# 1. Valid fixture passes
seed_valid "$tmp/valid"
out="$("$here/check-fastlane.sh" "$tmp/valid")" || fail "valid fixture must pass"
[[ "$out" == *"fastlane check passed"* ]] || fail "unexpected pass output: $out"

# 2. Subtitle over 30 chars fails
seed_valid "$tmp/long-subtitle"
printf 'This subtitle has 31 characters\n' >"$tmp/long-subtitle/fastlane/metadata/en-US/subtitle.txt"
if err="$("$here/check-fastlane.sh" "$tmp/long-subtitle" 2>&1)"; then
  fail "31-char subtitle must fail"
fi
[[ "$err" == *"subtitle.txt"* ]] || fail "must name subtitle.txt, got: $err"

# 3. Subtitle containing standalone "AI" fails
seed_valid "$tmp/ai-subtitle"
printf 'Calm AI baby sleep planner\n' >"$tmp/ai-subtitle/fastlane/metadata/en-US/subtitle.txt"
if err="$("$here/check-fastlane.sh" "$tmp/ai-subtitle" 2>&1)"; then
  fail "subtitle with AI must fail"
fi
[[ "$err" == *"subtitle.txt"* ]] || fail "must name subtitle.txt for AI guard, got: $err"

# 4. Keywords over 100 chars fails
seed_valid "$tmp/long-keywords"
printf '%0101d\n' 0 | tr '0' 'a' >"$tmp/long-keywords/fastlane/metadata/en-US/keywords.txt"
if err="$("$here/check-fastlane.sh" "$tmp/long-keywords" 2>&1)"; then
  fail "101-char keywords must fail"
fi
[[ "$err" == *"keywords.txt"* ]] || fail "must name keywords.txt, got: $err"

# 5. Promotional text over 170 chars fails
seed_valid "$tmp/long-promo"
printf '%0171d\n' 0 | tr '0' 'a' >"$tmp/long-promo/fastlane/metadata/en-US/promotional_text.txt"
if err="$("$here/check-fastlane.sh" "$tmp/long-promo" 2>&1)"; then
  fail "171-char promotional_text must fail"
fi
[[ "$err" == *"promotional_text.txt"* ]] || fail "must name promotional_text.txt, got: $err"

# 6. Committed phone_number.txt fails
seed_valid "$tmp/phone-pii"
printf '+15551234567\n' >"$tmp/phone-pii/fastlane/metadata/review_information/phone_number.txt"
if err="$("$here/check-fastlane.sh" "$tmp/phone-pii" 2>&1)"; then
  fail "committed phone_number.txt must fail"
fi
[[ "$err" == *"phone_number.txt"* ]] || fail "must name phone_number.txt, got: $err"

# 7. Committed OpenRouter key fails
seed_valid "$tmp/leaked-key"
printf 'Use key sk-or-v1-deadbeef1234567890 for testing.\n' >"$tmp/leaked-key/fastlane/metadata/review_information/notes.txt"
if err="$("$here/check-fastlane.sh" "$tmp/leaked-key" 2>&1)"; then
  fail "committed OpenRouter key must fail"
fi
[[ "$err" == *"secret"* ]] || fail "must report secret hygiene failure, got: $err"

# 8. Committed .p8 key file fails
seed_valid "$tmp/leaked-p8"
printf 'fake\n' >"$tmp/leaked-p8/fastlane/AuthKey_ABC123.p8"
if err="$("$here/check-fastlane.sh" "$tmp/leaked-p8" 2>&1)"; then
  fail "committed .p8 key must fail"
fi
[[ "$err" == *".p8"* ]] || fail "must report .p8 file, got: $err"

# 9. Medical category fails
seed_valid "$tmp/medical-cat"
printf 'MEDICAL\n' >"$tmp/medical-cat/fastlane/metadata/primary_category.txt"
if err="$("$here/check-fastlane.sh" "$tmp/medical-cat" 2>&1)"; then
  fail "MEDICAL category must fail"
fi
[[ "$err" == *"primary_category.txt"* ]] || fail "must name primary_category.txt, got: $err"

# 10. Invalid screenshot PNG dimensions under screenshots/en-US/ fails
seed_valid "$tmp/bad-shot"
mkdir -p "$tmp/bad-shot/fastlane/screenshots/en-US"
node -e '
const fs = require("fs");
const buf = Buffer.alloc(24);
Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(buf, 0);
buf.writeUInt32BE(13, 8);
buf.write("IHDR", 12);
buf.writeUInt32BE(500, 16);
buf.writeUInt32BE(500, 20);
fs.writeFileSync(process.argv[1], buf);
' "$tmp/bad-shot/fastlane/screenshots/en-US/01_Home.png"
if err="$("$here/check-fastlane.sh" "$tmp/bad-shot" 2>&1)"; then
  fail "500x500 screenshot must fail dimension check"
fi
[[ "$err" == *"500x500"* ]] || fail "must report invalid dimensions, got: $err"

# 11. Valid App Store Connect 1320x2868 screenshot passes
seed_valid "$tmp/good-shot"
mkdir -p "$tmp/good-shot/fastlane/screenshots/en-US"
node -e '
const fs = require("fs");
const buf = Buffer.alloc(24);
Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(buf, 0);
buf.writeUInt32BE(13, 8);
buf.write("IHDR", 12);
buf.writeUInt32BE(1320, 16);
buf.writeUInt32BE(2868, 20);
fs.writeFileSync(process.argv[1], buf);
' "$tmp/good-shot/fastlane/screenshots/en-US/iPhone-6.9-01_Home.png"
"$here/check-fastlane.sh" "$tmp/good-shot" >/dev/null || fail "valid 1320x2868 PNG must pass"

# 12. More than 10 screenshots across portrait+landscape in the same ASC display slot fails
seed_valid "$tmp/too-many-shots"
mkdir -p "$tmp/too-many-shots/fastlane/screenshots/en-US"
node -e '
const fs = require("fs");
const path = require("path");
const dir = process.argv[1];
const writePng = (name, w, h) => {
  const buf = Buffer.alloc(24);
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(buf, 0);
  buf.writeUInt32BE(13, 8);
  buf.write("IHDR", 12);
  buf.writeUInt32BE(w, 16);
  buf.writeUInt32BE(h, 20);
  fs.writeFileSync(path.join(dir, name), buf);
};
for (let i = 1; i <= 6; i++) writePng(`iPad-p-${i}.png`, 2064, 2752);
for (let i = 1; i <= 5; i++) writePng(`iPad-l-${i}.png`, 2752, 2064);
' "$tmp/too-many-shots/fastlane/screenshots/en-US"
if err="$("$here/check-fastlane.sh" "$tmp/too-many-shots" 2>&1)"; then
  fail "11 screenshots across portrait+landscape in same iPad 13 slot must fail"
fi
[[ "$err" == *"APP_IPAD_PRO_3GEN_129"* ]] || fail "must report ASC display slot overflow, got: $err"

# 13. PrivacyInfo.xcprivacy with malformed XML fails
seed_valid "$tmp/bad-privacy-xml"
printf '<plist><dict><unclosed></plist>\n' >"$tmp/bad-privacy-xml/Lull/Resources/PrivacyInfo.xcprivacy"
if err="$("$here/check-fastlane.sh" "$tmp/bad-privacy-xml" 2>&1)"; then
  fail "malformed PrivacyInfo.xcprivacy XML must fail"
fi
[[ "$err" == *"PrivacyInfo.xcprivacy"* ]] || fail "must name PrivacyInfo.xcprivacy on invalid XML, got: $err"

# 14. PrivacyInfo.xcprivacy missing NSPrivacyCollectedDataTypeName fails
seed_valid "$tmp/missing-privacy-name"
python3 - "$tmp/missing-privacy-name/Lull/Resources/PrivacyInfo.xcprivacy" <<'PY'
import plistlib, sys
p = sys.argv[1]
with open(p, "rb") as f:
    d = plistlib.load(f)
d["NSPrivacyCollectedDataTypes"] = [
    x for x in d["NSPrivacyCollectedDataTypes"]
    if x["NSPrivacyCollectedDataType"] != "NSPrivacyCollectedDataTypeName"
]
with open(p, "wb") as f:
    plistlib.dump(d, f)
PY
if err="$("$here/check-fastlane.sh" "$tmp/missing-privacy-name" 2>&1)"; then
  fail "PrivacyInfo.xcprivacy missing NSPrivacyCollectedDataTypeName must fail"
fi
[[ "$err" == *"NSPrivacyCollectedDataTypeName"* ]] || fail "must report missing NSPrivacyCollectedDataTypeName, got: $err"

# 15. PrivacyInfo.xcprivacy with wrong flags/purposes on NSPrivacyCollectedDataTypeName fails
seed_valid "$tmp/bad-privacy-flags"
python3 - "$tmp/bad-privacy-flags/Lull/Resources/PrivacyInfo.xcprivacy" <<'PY'
import plistlib, sys
p = sys.argv[1]
with open(p, "rb") as f:
    d = plistlib.load(f)
for x in d["NSPrivacyCollectedDataTypes"]:
    if x["NSPrivacyCollectedDataType"] == "NSPrivacyCollectedDataTypeName":
        x["NSPrivacyCollectedDataTypeLinked"] = False
        x["NSPrivacyCollectedDataTypeTracking"] = True
        x["NSPrivacyCollectedDataTypePurposes"] = []
with open(p, "wb") as f:
    plistlib.dump(d, f)
PY
if err="$("$here/check-fastlane.sh" "$tmp/bad-privacy-flags" 2>&1)"; then
  fail "PrivacyInfo.xcprivacy with invalid flags/purposes must fail"
fi
[[ "$err" == *"NSPrivacyCollectedDataTypeLinked"* && "$err" == *"NSPrivacyCollectedDataTypeTracking"* && "$err" == *"NSPrivacyCollectedDataTypePurposes"* ]] || fail "must report invalid Linked/Tracking/Purposes, got: $err"

# 16. PrivacyInfo.xcprivacy missing NSPrivacyCollectedDataTypeProductInteraction fails
seed_valid "$tmp/missing-privacy-interaction"
python3 - "$tmp/missing-privacy-interaction/Lull/Resources/PrivacyInfo.xcprivacy" <<'PY'
import plistlib, sys
p = sys.argv[1]
with open(p, "rb") as f:
    d = plistlib.load(f)
d["NSPrivacyCollectedDataTypes"] = [
    x for x in d["NSPrivacyCollectedDataTypes"]
    if x["NSPrivacyCollectedDataType"] != "NSPrivacyCollectedDataTypeProductInteraction"
]
with open(p, "wb") as f:
    plistlib.dump(d, f)
PY
if err="$("$here/check-fastlane.sh" "$tmp/missing-privacy-interaction" 2>&1)"; then
  fail "PrivacyInfo.xcprivacy missing NSPrivacyCollectedDataTypeProductInteraction must fail"
fi
[[ "$err" == *"NSPrivacyCollectedDataTypeProductInteraction"* ]] || fail "must report missing NSPrivacyCollectedDataTypeProductInteraction, got: $err"

# 17. ProductInteraction linked to the user, or for app functionality, fails
seed_valid "$tmp/bad-privacy-interaction"
python3 - "$tmp/bad-privacy-interaction/Lull/Resources/PrivacyInfo.xcprivacy" <<'PY'
import plistlib, sys
p = sys.argv[1]
with open(p, "rb") as f:
    d = plistlib.load(f)
for x in d["NSPrivacyCollectedDataTypes"]:
    if x["NSPrivacyCollectedDataType"] == "NSPrivacyCollectedDataTypeProductInteraction":
        x["NSPrivacyCollectedDataTypeLinked"] = True
        x["NSPrivacyCollectedDataTypePurposes"] = ["NSPrivacyCollectedDataTypePurposeAppFunctionality"]
with open(p, "wb") as f:
    plistlib.dump(d, f)
PY
if err="$("$here/check-fastlane.sh" "$tmp/bad-privacy-interaction" 2>&1)"; then
  fail "linked or non-analytics ProductInteraction must fail"
fi
[[ "$err" == *"NSPrivacyCollectedDataTypeProductInteraction must set NSPrivacyCollectedDataTypeLinked = false"* && "$err" == *"NSPrivacyCollectedDataTypePurposeAnalytics"* ]] || fail "must report ProductInteraction Linked/Purposes, got: $err"

# 18. An undeclared extra data type fails
seed_valid "$tmp/extra-privacy-type"
python3 - "$tmp/extra-privacy-type/Lull/Resources/PrivacyInfo.xcprivacy" <<'PY'
import plistlib, sys
p = sys.argv[1]
with open(p, "rb") as f:
    d = plistlib.load(f)
d["NSPrivacyCollectedDataTypes"].append({
    "NSPrivacyCollectedDataType": "NSPrivacyCollectedDataTypePreciseLocation",
    "NSPrivacyCollectedDataTypeLinked": False,
    "NSPrivacyCollectedDataTypeTracking": False,
    "NSPrivacyCollectedDataTypePurposes": ["NSPrivacyCollectedDataTypePurposeAnalytics"],
})
with open(p, "wb") as f:
    plistlib.dump(d, f)
PY
if err="$("$here/check-fastlane.sh" "$tmp/extra-privacy-type" 2>&1)"; then
  fail "an unexpected collected data type must fail"
fi
[[ "$err" == *"unexpected NSPrivacyCollectedDataTypes: NSPrivacyCollectedDataTypePreciseLocation"* ]] || fail "must report the unexpected type, got: $err"

# 18b. The widget extension's privacy manifest (LUL-10): a missing one, tracking, or collected data fails; a clean one passes
widget_manifest() {
  local root="$1" tracking="$2" collected="$3"
  mkdir -p "$root/LullWidgets/Resources"
  cat >"$root/LullWidgets/Resources/PrivacyInfo.xcprivacy" <<EOF2
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>NSPrivacyTracking</key>
	<$tracking/>
	<key>NSPrivacyTrackingDomains</key>
	<array/>
	<key>NSPrivacyCollectedDataTypes</key>
	$collected
	<key>NSPrivacyAccessedAPITypes</key>
	<array/>
</dict>
</plist>
EOF2
}
seed_valid "$tmp/widget-ok"; widget_manifest "$tmp/widget-ok" false "<array/>"
"$here/check-fastlane.sh" "$tmp/widget-ok" >/dev/null 2>&1 || fail "a clean widget privacy manifest must pass"
seed_valid "$tmp/widget-missing"; mkdir -p "$tmp/widget-missing/LullWidgets"
if err="$("$here/check-fastlane.sh" "$tmp/widget-missing" 2>&1)"; then fail "a missing widget privacy manifest must fail"; fi
[[ "$err" == *"missing required file: LullWidgets/Resources/PrivacyInfo.xcprivacy"* ]] || fail "must name the widget manifest, got: $err"
seed_valid "$tmp/widget-track"; widget_manifest "$tmp/widget-track" true "<array/>"
if err="$("$here/check-fastlane.sh" "$tmp/widget-track" 2>&1)"; then fail "a tracking widget manifest must fail"; fi
[[ "$err" == *"LullWidgets/Resources/PrivacyInfo.xcprivacy: NSPrivacyTracking must be false"* ]] || fail "must report tracking, got: $err"
seed_valid "$tmp/widget-collect"; widget_manifest "$tmp/widget-collect" false "<array><dict><key>NSPrivacyCollectedDataType</key><string>NSPrivacyCollectedDataTypeName</string></dict></array>"
if err="$("$here/check-fastlane.sh" "$tmp/widget-collect" 2>&1)"; then fail "collected data in the widget manifest must fail"; fi
[[ "$err" == *"NSPrivacyCollectedDataTypes must be empty"* ]] || fail "must report collected data, got: $err"

# 19. Invalid Ruby syntax & ScreenshotHelpers unit tests when ruby is available
tests=22
if command -v ruby >/dev/null 2>&1; then
  tests=25
  seed_valid "$tmp/bad-ruby"
  printf 'platform :ios do\n  lane :broken do\n' >"$tmp/bad-ruby/fastlane/Fastfile"
  if err="$("$here/check-fastlane.sh" "$tmp/bad-ruby" 2>&1)"; then
    fail "invalid Ruby syntax must fail"
  fi
  [[ "$err" == *"Fastfile"* ]] || fail "must name Fastfile on syntax error, got: $err"

  ruby -I"$here/../ios/fastlane" -e '
    require "json"
    require "screenshot_helpers"

    simctl = JSON.generate({
      "devices" => {
        "com.apple.CoreSimulator.SimRuntime.iOS-26-2" => [
          { "name" => "iPhone 17 Pro Max", "udid" => "OLD-PM", "isAvailable" => true },
          { "name" => "iPad Pro 13-inch (M4)", "udid" => "OLD-PAD", "isAvailable" => true }
        ],
        "com.apple.CoreSimulator.SimRuntime.iOS-26-5" => [
          { "name" => "iPhone 17 Pro Max", "udid" => "NEW-PM", "isAvailable" => true },
          { "name" => "iPhone 17 Pro", "udid" => "NEW-PRO", "isAvailable" => true },
          { "name" => "iPad Pro 13-inch (M5)", "udid" => "NEW-PAD", "isAvailable" => true },
          { "name" => "iPhone 16 Plus", "udid" => "UNAVAIL", "isAvailable" => false }
        ]
      }
    })

    res = ScreenshotHelpers.resolve_targets(simctl, ScreenshotHelpers::DEFAULT_PRESETS)
    raise "expected 3 default targets, got #{res[:targets].size}" unless res[:targets].size == 3
    raise "must pick newest runtime" unless res[:targets][0][:udid] == "NEW-PM"
    raise "must resolve iPhone 6.3" unless res[:targets][1][:udid] == "NEW-PRO"
    raise "default iPad target must be landscape" unless res[:targets][2][:udid] == "NEW-PAD" && res[:targets][2][:orientation] == "landscape"

    both_ipad = ScreenshotHelpers.resolve_targets(simctl, %w[ipad_13 ipad_13_landscape])
    raise "must allow portrait + landscape on same iPad UDID" unless both_ipad[:targets].size == 2 && both_ipad[:targets][0][:orientation] == "portrait" && both_ipad[:targets][1][:orientation] == "landscape"

    dedup = ScreenshotHelpers.resolve_targets(simctl, ["iphone_69", "iPhone 17 Pro Max"])
    raise "must deduplicate same UDID + orientation" unless dedup[:targets].size == 1

    missing = ScreenshotHelpers.resolve_targets(simctl, ["iphone_65"])
    raise "unavailable device must warn, not resolve" unless missing[:targets].empty? && !missing[:warnings].empty?

    raise "1320x2868 must be valid" unless ScreenshotHelpers.allowed_dimension?(1320, 2868)
    raise "1320x2868 portrait must be valid" unless ScreenshotHelpers.allowed_dimension?(1320, 2868, orientation: "portrait")
    raise "1320x2868 must fail landscape check" if ScreenshotHelpers.allowed_dimension?(1320, 2868, orientation: "landscape")
    raise "2064x2752 must be valid" unless ScreenshotHelpers.allowed_dimension?(2064, 2752)
    raise "2064x2752 must fail landscape check" if ScreenshotHelpers.allowed_dimension?(2064, 2752, orientation: "landscape")
    raise "2752x2064 must pass landscape check" unless ScreenshotHelpers.allowed_dimension?(2752, 2064, orientation: "landscape")
    raise "2752x2064 must fail portrait check" if ScreenshotHelpers.allowed_dimension?(2752, 2064, orientation: "portrait")
    raise "500x500 must be rejected" if ScreenshotHelpers.allowed_dimension?(500, 500)

    require "tmpdir"
    Dir.mktmpdir do |shot_dir|
      write_png = ->(name, w, h) do
        buf = "\x89PNG\r\n\x1a\n".b + [13].pack("N") + "IHDR".b + [w, h].pack("NN")
        File.binwrite(File.join(shot_dir, name), buf)
      end
      write_png.call("iPad-13-01_Home.png", 2064, 2752)
      write_png.call("iPad-13-Landscape-01_Home.png", 2752, 2064)
      val = ScreenshotHelpers.validate_screenshots_dir(
        shot_dir,
        expected_orientations: { "iPad-13" => "portrait", "iPad-13-Landscape" => "landscape" }
      )
      raise "longest prefix must match landscape first, got: #{val[:errors]}" unless val[:errors].empty? && val[:files].size == 2
    end
  ' || fail "ScreenshotHelpers Ruby unit tests failed"

  ruby "$here/../ios/fastlane/asc_signing_helpers_test.rb" >/dev/null || fail "AscSigningHelpers Ruby unit tests failed"
  ruby "$here/../ios/fastlane/widget_extension_verify_test.rb" >/dev/null || fail "WidgetExtensionVerify Ruby unit tests failed"
fi

echo "check-fastlane: $tests tests passed"
