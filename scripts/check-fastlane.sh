#!/usr/bin/env bash
# Validates ios/fastlane config, App Store Connect metadata limits, public-repo
# secret/PII hygiene, PrivacyInfo.xcprivacy, and Ruby syntax (when ruby is installed or REQUIRE_RUBY=1).
set -euo pipefail

ios_dir="${1:-$(cd "$(dirname "$0")/.." && pwd)/ios}"

node - "$ios_dir" <<'NODE'
const fs = require("node:fs");
const path = require("node:path");

const iosDir = process.argv[2];
const fastlaneDir = path.join(iosDir, "fastlane");
const metaDir = path.join(fastlaneDir, "metadata");
const errors = [];

const fail = (msg) => errors.push(msg);

const readTrimmed = (relFromIos) => {
  const full = path.join(iosDir, relFromIos);
  if (!fs.existsSync(full)) {
    fail(`missing required file: ${relFromIos}`);
    return null;
  }
  return fs.readFileSync(full, "utf8").replace(/\r\n/g, "\n").trim();
};

// 1. Required Fastlane configuration files
for (const rel of [
  "Gemfile",
  "fastlane/Appfile",
  "fastlane/Deliverfile",
  "fastlane/Fastfile",
  "fastlane/screenshot_helpers.rb",
  "fastlane/asc_signing_helpers.rb",
]) {
  const val = readTrimmed(rel);
  if (val !== null && val.length === 0) {
    fail(`empty required file: ${rel}`);
  }
}

// 2. App Store Connect metadata length limits (Unicode code points)
const charCount = (str) => Array.from(str).length;

const lengthRules = [
  ["fastlane/metadata/copyright.txt", 1, 200],
  ["fastlane/metadata/en-US/name.txt", 1, 30],
  ["fastlane/metadata/en-US/subtitle.txt", 1, 30],
  ["fastlane/metadata/en-US/keywords.txt", 1, 100],
  ["fastlane/metadata/en-US/promotional_text.txt", 1, 170],
  ["fastlane/metadata/en-US/description.txt", 1, 4000],
  ["fastlane/metadata/en-US/release_notes.txt", 1, 4000],
  ["fastlane/metadata/review_information/first_name.txt", 1, 100],
  ["fastlane/metadata/review_information/last_name.txt", 1, 100],
  ["fastlane/metadata/review_information/email_address.txt", 3, 200],
  ["fastlane/metadata/review_information/notes.txt", 1, 4000],
];

const values = {};
for (const [rel, min, max] of lengthRules) {
  const val = readTrimmed(rel);
  if (val === null) continue;
  values[rel] = val;
  const len = charCount(val);
  if (len < min || len > max) {
    fail(`${rel}: length ${len} outside allowed range ${min}..${max}`);
  }
}

// 3. Semantic metadata checks
const subtitle = values["fastlane/metadata/en-US/subtitle.txt"];
if (subtitle && /\bAI\b/.test(subtitle)) {
  fail(`fastlane/metadata/en-US/subtitle.txt: subtitle must not contain standalone "AI"`);
}

const keywords = values["fastlane/metadata/en-US/keywords.txt"];
if (keywords && /,\s+|\s+,/.test(keywords)) {
  fail(`fastlane/metadata/en-US/keywords.txt: remove spaces around commas to preserve 100-char budget`);
}

const email = values["fastlane/metadata/review_information/email_address.txt"];
if (email && !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) {
  fail(`fastlane/metadata/review_information/email_address.txt: invalid email "${email}"`);
}

for (const rel of [
  "fastlane/metadata/en-US/marketing_url.txt",
  "fastlane/metadata/en-US/support_url.txt",
  "fastlane/metadata/en-US/privacy_url.txt",
]) {
  const url = readTrimmed(rel);
  if (url !== null && !/^https:\/\/[^\s]+$/.test(url)) {
    fail(`${rel}: must be a valid https:// URL (got "${url}")`);
  }
}

const allowedCategories = new Set([
  "BOOKS", "BUSINESS", "DEVELOPER_TOOLS", "EDUCATION", "ENTERTAINMENT",
  "FINANCE", "FOOD_AND_DRINK", "GAMES", "GRAPHICS_AND_DESIGN",
  "HEALTH_AND_FITNESS", "LIFESTYLE", "MAGAZINES_AND_NEWSPAPERS",
  "MUSIC", "NAVIGATION", "NEWS", "PHOTO_AND_VIDEO", "PRODUCTIVITY",
  "REFERENCE", "SHOPPING", "SOCIAL_NETWORKING", "SPORTS", "TRAVEL",
  "UTILITIES", "WEATHER",
]);

for (const [rel, required] of [
  ["fastlane/metadata/primary_category.txt", true],
  ["fastlane/metadata/secondary_category.txt", false],
]) {
  const full = path.join(iosDir, rel);
  if (!fs.existsSync(full)) {
    if (required) fail(`missing required file: ${rel}`);
    continue;
  }
  const cat = fs.readFileSync(full, "utf8").trim();
  if (!allowedCategories.has(cat)) {
    fail(`${rel}: invalid or disallowed category "${cat}" (note: MEDICAL is intentionally excluded)`);
  }
}

// 4. Forbidden PII / credential files under fastlane/
const forbiddenRelFiles = [
  "fastlane/metadata/review_information/phone_number.txt",
  "fastlane/metadata/review_information/demo_user.txt",
  "fastlane/metadata/review_information/demo_password.txt",
];
for (const rel of forbiddenRelFiles) {
  if (fs.existsSync(path.join(iosDir, rel))) {
    fail(`forbidden PII/credential file present in git tree: ${rel}`);
  }
}

// 5. Recursive scan for forbidden key files or leaked secrets / model IDs
const secretPatterns = [
  [/sk-or-v1-[A-Za-z0-9_-]{8,}/, "OpenRouter API key"],
  [/-----BEGIN [A-Z ]*PRIVATE KEY-----/, "private key material"],
  [/<PASTE_[A-Z0-9_]+>/, "unfilled secret placeholder"],
  [/\b(?:anthropic\/claude-|google\/gemini-|openai\/gpt-)/i, "managed OpenRouter model ID"],
];

const walk = (dir) => {
  if (!fs.existsSync(dir)) return;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    const rel = path.relative(iosDir, full);
    if (entry.isDirectory()) {
      walk(full);
      continue;
    }
    if (/\.(p8|pem)$/i.test(entry.name) || /^api_key.*\.json$/i.test(entry.name)) {
      fail(`forbidden credential file under fastlane/: ${rel}`);
      continue;
    }
    if (/\.(png|jpe?g|webp|gif|pdf|ico)$/i.test(entry.name)) {
      continue;
    }
    const content = fs.readFileSync(full, "utf8");
    for (const [re, label] of secretPatterns) {
      if (re.test(content)) {
        fail(`secret hygiene failure (${label}) in ${rel}`);
      }
    }
  }
};
walk(fastlaneDir);

// 5b. Validate PNG screenshots under fastlane/screenshots/ if any exist
const dimToAscSlot = new Map([
  ["1320x2868", "APP_IPHONE_69"], ["2868x1320", "APP_IPHONE_69"],
  ["1290x2796", "APP_IPHONE_69"], ["2796x1290", "APP_IPHONE_69"],
  ["1260x2736", "APP_IPHONE_69"], ["2736x1260", "APP_IPHONE_69"],
  ["1284x2778", "APP_IPHONE_65"], ["2778x1284", "APP_IPHONE_65"],
  ["1242x2688", "APP_IPHONE_65"], ["2688x1242", "APP_IPHONE_65"],
  ["1206x2622", "APP_IPHONE_63"], ["2622x1206", "APP_IPHONE_63"],
  ["1179x2556", "APP_IPHONE_63"], ["2556x1179", "APP_IPHONE_63"],
  ["1170x2532", "APP_IPHONE_63"], ["2532x1170", "APP_IPHONE_63"],
  ["2064x2752", "APP_IPAD_PRO_3GEN_129"], ["2752x2064", "APP_IPAD_PRO_3GEN_129"],
  ["2048x2732", "APP_IPAD_PRO_3GEN_129"], ["2732x2048", "APP_IPAD_PRO_3GEN_129"],
  ["1668x2420", "APP_IPAD_PRO_11"], ["2420x1668", "APP_IPAD_PRO_11"],
  ["1668x2388", "APP_IPAD_PRO_11"], ["2388x1668", "APP_IPAD_PRO_11"],
]);
const pngSig = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const shotCounts = new Map();
const screenshotsDir = path.join(fastlaneDir, "screenshots");

const walkShots = (dir) => {
  if (!fs.existsSync(dir)) return;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    const rel = path.relative(iosDir, full);
    if (entry.isDirectory()) {
      walkShots(full);
      continue;
    }
    if (!/\.png$/i.test(entry.name)) continue;
    const buf = fs.readFileSync(full);
    if (buf.length < 24 || !buf.subarray(0, 8).equals(pngSig) || buf.subarray(12, 16).toString("ascii") !== "IHDR") {
      fail(`invalid PNG screenshot header: ${rel}`);
      continue;
    }
    const width = buf.readUInt32BE(16);
    const height = buf.readUInt32BE(20);
    const key = `${width}x${height}`;
    const slot = dimToAscSlot.get(key);
    if (!slot) {
      fail(`unsupported App Store screenshot dimensions ${key} in ${rel}`);
      continue;
    }
    const locale = path.relative(screenshotsDir, path.dirname(full)) || "root";
    const slotKey = `${locale}:${slot}`;
    const count = (shotCounts.get(slotKey) || 0) + 1;
    shotCounts.set(slotKey, count);
    if (count > 10) {
      fail(`too many screenshots (${count} > 10) for ${slotKey}`);
    }
  }
};
walkShots(screenshotsDir);

if (errors.length > 0) {
  for (const err of errors) {
    console.error(`fastlane check error: ${err}`);
  }
  process.exit(1);
}
NODE

# 6b. Apple Watch privacy manifests (LUL-6): when the Watch targets exist, each must be present, untracked and collect only
# OtherUserContent + DeviceID for app functionality.
for watch_manifest in "$ios_dir/LullWatch/Resources/PrivacyInfo.xcprivacy" "$ios_dir/LullWatchWidgets/Resources/PrivacyInfo.xcprivacy"; do
  if [ -d "$ios_dir/LullWatch" ] || [ -d "$ios_dir/LullWatchWidgets" ]; then
    python3 - "$watch_manifest" <<'PY'
import os
import plistlib
import sys

path = sys.argv[1]
name = os.path.relpath(path, os.path.dirname(os.path.dirname(os.path.dirname(path))))
if not os.path.isfile(path):
    print(f"fastlane check error: missing required file: {name}", file=sys.stderr)
    sys.exit(1)
try:
    with open(path, "rb") as f:
        plist = plistlib.load(f)
except Exception as exc:
    print(f"fastlane check error: {name} is not valid plist XML: {exc}", file=sys.stderr)
    sys.exit(1)

errors = []
if plist.get("NSPrivacyTracking") is not False:
    errors.append(f"{name}: NSPrivacyTracking must be false")
if plist.get("NSPrivacyTrackingDomains") != []:
    errors.append(f"{name}: NSPrivacyTrackingDomains must be empty")
types = {}
for entry in plist.get("NSPrivacyCollectedDataTypes", []):
    types[entry.get("NSPrivacyCollectedDataType")] = entry
expected = {"NSPrivacyCollectedDataTypeOtherUserContent", "NSPrivacyCollectedDataTypeDeviceID"}
if set(types) != expected:
    errors.append(f"{name}: NSPrivacyCollectedDataTypes must be exactly {sorted(expected)}, got {sorted(t for t in types if t)}")
for dtype, entry in types.items():
    if entry.get("NSPrivacyCollectedDataTypeLinked") is not True or entry.get("NSPrivacyCollectedDataTypeTracking") is not False:
        errors.append(f"{name}: {dtype} must be linked and untracked")
    if entry.get("NSPrivacyCollectedDataTypePurposes") != ["NSPrivacyCollectedDataTypePurposeAppFunctionality"]:
        errors.append(f"{name}: {dtype} purposes must be [NSPrivacyCollectedDataTypePurposeAppFunctionality]")
if errors:
    for e in errors:
        print(f"fastlane check error: {e}", file=sys.stderr)
    sys.exit(1)
PY
  fi
done

# 6c. Home Screen / Lock Screen widget privacy manifest (LUL-10): when the extension exists its manifest must be present, untracked and
# declare no collected data (it only reads what the app wrote into the App Group).
if [ -d "$ios_dir/LullWidgets" ]; then
  python3 - "$ios_dir/LullWidgets/Resources/PrivacyInfo.xcprivacy" <<'PY'
import os
import plistlib
import sys

path = sys.argv[1]
name = "LullWidgets/Resources/PrivacyInfo.xcprivacy"
if not os.path.isfile(path):
    print(f"fastlane check error: missing required file: {name}", file=sys.stderr)
    sys.exit(1)
try:
    with open(path, "rb") as f:
        plist = plistlib.load(f)
except Exception as exc:
    print(f"fastlane check error: {name} is not valid plist XML: {exc}", file=sys.stderr)
    sys.exit(1)

errors = []
if plist.get("NSPrivacyTracking") is not False:
    errors.append(f"{name}: NSPrivacyTracking must be false")
if plist.get("NSPrivacyTrackingDomains") != []:
    errors.append(f"{name}: NSPrivacyTrackingDomains must be empty")
if plist.get("NSPrivacyCollectedDataTypes") != []:
    errors.append(f"{name}: NSPrivacyCollectedDataTypes must be empty")
if errors:
    for e in errors:
        print(f"fastlane check error: {e}", file=sys.stderr)
    sys.exit(1)
PY
fi

# 6. PrivacyInfo.xcprivacy validation
python3 - "$ios_dir/Lull/Resources/PrivacyInfo.xcprivacy" <<'PY'
import os
import plistlib
import sys

manifest_path = sys.argv[1]
errors = []

if not os.path.isfile(manifest_path):
    print(f"fastlane check error: missing required file: Lull/Resources/PrivacyInfo.xcprivacy", file=sys.stderr)
    sys.exit(1)

try:
    with open(manifest_path, "rb") as f:
        plist = plistlib.load(f)
except Exception as exc:
    print(f"fastlane check error: Lull/Resources/PrivacyInfo.xcprivacy is not valid plist XML: {exc}", file=sys.stderr)
    sys.exit(1)

if not isinstance(plist, dict):
    errors.append("Lull/Resources/PrivacyInfo.xcprivacy: root element must be a dict")
else:
    if plist.get("NSPrivacyTracking") is not False:
        errors.append("Lull/Resources/PrivacyInfo.xcprivacy: NSPrivacyTracking must be false")

    collected = plist.get("NSPrivacyCollectedDataTypes")
    app_functionality = (True, ["NSPrivacyCollectedDataTypePurposeAppFunctionality"])
    # Per type: (NSPrivacyCollectedDataTypeLinked, NSPrivacyCollectedDataTypePurposes).
    expected_rules = {
        "NSPrivacyCollectedDataTypeName": app_functionality,
        "NSPrivacyCollectedDataTypeUserID": app_functionality,
        "NSPrivacyCollectedDataTypePurchaseHistory": app_functionality,
        "NSPrivacyCollectedDataTypeOtherUserContent": app_functionality,
        "NSPrivacyCollectedDataTypeDeviceID": app_functionality,
        "NSPrivacyCollectedDataTypeProductInteraction": (False, ["NSPrivacyCollectedDataTypePurposeAnalytics"]),
    }
    expected_types = list(expected_rules)
    if not isinstance(collected, list):
        errors.append("Lull/Resources/PrivacyInfo.xcprivacy: NSPrivacyCollectedDataTypes must be an array")
    else:
        seen = set()
        for idx, entry in enumerate(collected):
            if not isinstance(entry, dict):
                errors.append(f"Lull/Resources/PrivacyInfo.xcprivacy: NSPrivacyCollectedDataTypes[{idx}] must be a dict")
                continue
            dtype = entry.get("NSPrivacyCollectedDataType")
            if not isinstance(dtype, str) or not dtype:
                errors.append(f"Lull/Resources/PrivacyInfo.xcprivacy: NSPrivacyCollectedDataTypes[{idx}] missing NSPrivacyCollectedDataType string")
                continue
            if dtype in seen:
                errors.append(f"Lull/Resources/PrivacyInfo.xcprivacy: duplicate NSPrivacyCollectedDataType {dtype}")
            seen.add(dtype)
            if entry.get("NSPrivacyCollectedDataTypeTracking") is not False:
                errors.append(f"Lull/Resources/PrivacyInfo.xcprivacy: {dtype} must set NSPrivacyCollectedDataTypeTracking = false")
            rule = expected_rules.get(dtype)
            if rule is None:
                continue
            linked, purposes = rule
            if entry.get("NSPrivacyCollectedDataTypeLinked") is not linked:
                errors.append(f"Lull/Resources/PrivacyInfo.xcprivacy: {dtype} must set NSPrivacyCollectedDataTypeLinked = {str(linked).lower()}")
            if entry.get("NSPrivacyCollectedDataTypePurposes") != purposes:
                errors.append(f"Lull/Resources/PrivacyInfo.xcprivacy: {dtype} must set NSPrivacyCollectedDataTypePurposes = [{', '.join(purposes)}]")

        missing = [t for t in expected_types if t not in seen]
        if missing:
            errors.append(f"Lull/Resources/PrivacyInfo.xcprivacy: missing NSPrivacyCollectedDataTypes: {', '.join(missing)}")
        unexpected = sorted(seen - set(expected_types))
        if unexpected:
            errors.append(f"Lull/Resources/PrivacyInfo.xcprivacy: unexpected NSPrivacyCollectedDataTypes: {', '.join(unexpected)}")

if errors:
    for err in errors:
        print(f"fastlane check error: {err}", file=sys.stderr)
    sys.exit(1)
PY

# 7. Ruby syntax check
ruby_files=(
  "$ios_dir/Gemfile"
  "$ios_dir/fastlane/Appfile"
  "$ios_dir/fastlane/Deliverfile"
  "$ios_dir/fastlane/Fastfile"
  "$ios_dir/fastlane/screenshot_helpers.rb"
  "$ios_dir/fastlane/asc_signing_helpers.rb"
  "$ios_dir/fastlane/widget_extension_verify.rb"
)

if command -v ruby >/dev/null 2>&1; then
  for rf in "${ruby_files[@]}"; do
    ruby -c "$rf" >/dev/null
  done
  echo "fastlane check passed (metadata, hygiene, and ruby -c on ${#ruby_files[@]} files)"
else
  if [ "${REQUIRE_RUBY:-0}" = "1" ]; then
    echo "fastlane check error: ruby is required (REQUIRE_RUBY=1) but not installed" >&2
    exit 1
  fi
  echo "fastlane check passed (metadata and hygiene; ruby not installed locally, skipped ruby -c)"
fi
