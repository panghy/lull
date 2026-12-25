# Fastlane for Lull (iOS)

Version-controlled App Store metadata, screenshots, TestFlight uploads, and App Store releases for `baby.lull.app` (Apple ID `6844405353`, Team `6947A73B2N`).

## Prerequisites

- macOS with Xcode 26+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- Ruby 3.x + Bundler (`cd ios && bundle install`)
- An **App Store Connect API Key** (never commit keys, `.env` files, personal phone numbers, or OpenRouter keys)

## 1. Create an App Store Connect API Key

1. Open [App Store Connect](https://appstoreconnect.apple.com) → **Users and Access** → **Integrations** → **App Store Connect API** → **Team Keys**.
2. Click **Generate API Key**, name it e.g. `Lull Fastlane`, and assign the **App Manager** role.
3. Download the `.p8` file once (`AuthKey_<KEY_ID>.p8`) and store it outside the repository (for example `~/.appstoreconnect/AuthKey_<KEY_ID>.p8`, `chmod 600`).
4. Note the **Key ID** and **Issuer ID** from the top of the page.

## 2. Configure Local Environment Variables

Export the credentials in your shell (or a gitignored `ios/.env.local` sourced before running Fastlane):

```bash
export ASC_KEY_ID="YOUR_KEY_ID"
export ASC_ISSUER_ID="YOUR_ISSUER_UUID"

# Choose ONE of the following:
export ASC_KEY_FILEPATH="$HOME/.appstoreconnect/AuthKey_${ASC_KEY_ID}.p8"
# OR for CI / headless runners (base64-encoded .p8 content):
# export ASC_KEY_CONTENT="$(base64 < "$HOME/.appstoreconnect/AuthKey_${ASC_KEY_ID}.p8" | tr -d '\n')"
```

### Headless Xcode Cloud signing (Mac Studio / CI)

`beta` and other release lanes pass the same App Store Connect API key to `xcodebuild`
(`-authenticationKeyPath/-authenticationKeyID/-authenticationKeyIssuerID`) so cloud-managed signing works
without an Xcode GUI login. Credentials resolve in this order:

1. `ASC_KEY_ID` + `ASC_ISSUER_ID` + (`ASC_KEY_FILEPATH` or `ASC_KEY_CONTENT`).
2. A JSON file at `ASC_API_KEY_JSON_PATH`, or by default `~/.appstoreconnect/fastlane_api_key.json`, with `key_id`, `issuer_id`, and either `key` (PEM or base64 PEM) or `key_filepath`.
3. Neither set: falls back to plain `-allowProvisioningUpdates` (relies on the local Xcode account).

Inline keys are written to a `0600` temp `.p8` that is deleted when the build ends, even on failure. `asc_api_key` (metadata/TestFlight upload) uses the same resolution.

Release builds also handle four Mac Studio / Xcode 26 sharp edges automatically:

- **System `rsync` shim:** When Homebrew `rsync` precedes `/usr/bin/rsync` on `PATH`, `build_app` temporarily prepends a single-binary `rsync -> /usr/bin/rsync` shim so `xcodebuild -exportArchive` succeeds without affecting other tools, then restores `PATH` and removes the temp shim dir.
- **Masked `gym` signing output:** `-authenticationKeyPath`, `-authenticationKeyID`, and `-authenticationKeyIssuerID` are redacted to `[REDACTED]` in Fastlane's `Summary for gym` table and command logs while `xcodebuild` still receives the real flags.
- **Space-free `altool` `TMPDIR`:** `beta` and `release` wrap `altool` uploads in a fresh scratch directory under `DARWIN_USER_TEMP_DIR` (falling back to `/tmp`), restoring the caller's `TMPDIR` and deleting the scratch directory on exit so workspace paths with spaces do not break uploads.
- **Harmless `altool` resume warning:** If `altool` confirms `UPLOAD SUCCEEDED` and only logs `CDUploaderStateInfoResumeFilePath`, `beta` and `release` recover cleanly (completing TestFlight wait/changelog/group distribution or App Store submission) while still failing closed on any other error. `Fastfile` also sets `skip_docs` so local runs do not overwrite this `README.md`.

### Optional Environment Variables

| Variable | Purpose |
|---|---|
| `APP_REVIEW_PHONE` | Reviewer contact phone number (injected at runtime; never committed in git). |
| `APP_REVIEW_NOTES_BYOK_KEY` | Optional capped OpenRouter test key appended to App Review notes at upload time (never committed). |
| `APP_REVIEW_FIRST_NAME` / `LAST_NAME` / `EMAIL` | Override defaults from `metadata/review_information/`. |
| `TESTFLIGHT_GROUPS` | Comma-separated TestFlight groups for `beta` (default: `Family`). |
| `TESTFLIGHT_CHANGELOG` | "What to Test" notes for `beta` (required by `pilot` for non-interactive external submissions). |
| `TESTFLIGHT_DISTRIBUTE_EXTERNAL` | Override external TestFlight distribution for `beta` (defaults to `true` when `wait_processing` is `true` and `groups` is non-empty, such as `Family`; set `false` for internal-only uploads). |
| `TESTFLIGHT_SUBMIT_BETA_REVIEW` | Override TestFlight Beta App Review submission for `beta` (defaults to `distribute_external`). |
| `FASTLANE_TEST_DESTINATION` | Simulator destination for unit tests (default: `platform=iOS Simulator,name=iPhone 17 Pro`). |
| `FASTLANE_SCREENSHOT_DEVICES` | Comma-separated presets (`iphone_69`, `iphone_65`, `iphone_63`, `ipad_13_landscape`, `ipad_13`) or simulator names for `screenshots` (default: `iphone_69,iphone_63,ipad_13_landscape`). |
| `FASTLANE_SCREENSHOT_LOCALE` | Target locale folder under `fastlane/screenshots/` (default: `en-US`). |
| `FASTLANE_DELIVER_FORCE` | Set to `false` to inspect the HTML metadata preview before uploading (default: `true`). |

## 3. Lanes

Run all commands from `ios/`:

```bash
# Validate metadata character limits, public-repo secret hygiene, screenshot PNG dimensions, and Ruby syntax (no Apple auth needed)
bundle exec fastlane ios validate

# Push version-controlled metadata (+ screenshots if present under fastlane/screenshots/) to ASC
bundle exec fastlane ios metadata

# Pull latest metadata down from App Store Connect (automatically scrubs review_information phone/demo files)
bundle exec fastlane ios metadata_pull
# Optional: also pull screenshots
bundle exec fastlane ios metadata_pull screenshots:true

# Build Release IPA (runs xcodegen, LullTests, and pre-upload IPA verification), upload to TestFlight, and submit for external Family group review
bundle exec fastlane ios beta changelog:"Sandbox billing test"
# Optional flags:
# bundle exec fastlane ios beta changelog:"Sandbox billing test" groups:"Family"
# bundle exec fastlane ios beta distribute_external:false
# bundle exec fastlane ios beta skip_tests:true wait_processing:false

# Build Release IPA + upload binary, metadata, and screenshots to App Store Connect
# submit_for_review defaults to false so submission is always explicit
bundle exec fastlane ios release
# To also submit for App Review explicitly:
# bundle exec fastlane ios release submit_for_review:true

# Capture automated mocked App Store + App Review screenshots across iPhone 6.9", iPhone 6.3", and iPad 13" (landscape)
bundle exec fastlane ios screenshots
# Optional custom devices (e.g. add iPad portrait):
# bundle exec fastlane ios screenshots devices:"iphone_69,ipad_13_landscape,ipad_13"
```

## How This Integrates with `ios/project.yml`

- **XcodeGen:** Build lanes run `xcodegen generate` automatically (`Lull.xcodeproj` stays gitignored).
- **Build numbers:** `ios/project.yml` runs a pre-signing `Set build number` script on `Release` builds that sets `CFBundleVersion` to UTC `yymmddHHMM`, so every archive gets a unique, rising build number without editing tracked files.
- **Pre-upload IPA checks:** Before uploading to TestFlight or App Store Connect, `Fastfile` inspects the signed `.ipa` to verify `PrivacyInfo.xcprivacy` passes `plutil -lint`, local `Products.storekit` is **not** bundled, and signed entitlements include `aps-environment = production` and `com.apple.developer.usernotifications.time-sensitive = true`.
- **Subscriptions & Privacy Labels:** Subscription SKUs (`Lull Family Plans`) and App Privacy Nutrition Labels are managed in App Store Connect and documented in `ios/APP_STORE_REVIEW_NOTES.md`.
