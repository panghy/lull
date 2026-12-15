# App Store & App Review Screenshots

Automated screenshots are generated from deterministic mocked data (`LULL_MOCK=1`, fixed clock `2026-12-08T15:30` inside Nap 3's window so the sleep-zone bar is visible, dark appearance, clean Apple `9:41` status bar) by [`ios/LullUITests/AppStoreScreenshotTests.swift`](../../LullUITests/AppStoreScreenshotTests.swift) and orchestrated by `fastlane ios screenshots`.

## Generate Screenshots

From `ios/`:

```bash
# Default multi-device run: iPhone 6.9", iPhone 6.3", and iPad 13" (landscape)
bundle exec fastlane ios screenshots

# Customize device presets or pass literal Xcode simulator names
bundle exec fastlane ios screenshots devices:"iphone_69,ipad_13_landscape,ipad_13"
bundle exec fastlane ios screenshots devices:"iPhone 17 Pro Max,iPad Pro 13-inch (M5)@landscape"

# Also include the Plan Picker screenshot in the public App Store listing folder
bundle exec fastlane ios screenshots include_plan_picker_in_listing:true
```

## Outputs

1. **App Store Listing Screenshots** (`ios/fastlane/screenshots/en-US/`):
   - `<Device>-01_Home.png` — Live day ring, sleep/feed arc, predicted feed, and calm AI status line
   - `<Device>-02_Timeline.png` (iPhone) / `<Device>-02_QuickLog.png` (iPad) — Today timeline on iPhone; Liquid Glass quick-log popover over the two-column Home view on iPad
   - `<Device>-03_Chat.png` — Ask Lull conversation with follow-up suggestions
   - `<Device>-04_Stats.png` — 14-day sleep, feeding, and diaper charts
   - `<Device>-05_History.png` — Full day log showing whole-family caregiver sync
2. **App Review Screenshots** (`ios/build/fastlane/review_screenshots/en-US/`, gitignored):
   - `<Device>-review_01_PlanPicker.png` — Subscription Plan Picker (for App Store Connect In-App Purchase Review Information)
   - `<Device>-review_02_Settings_Subscription.png` — Settings → Subscription on Standard (managed AI posture)

## Uploading with Fastlane

- When `ios/fastlane/screenshots/en-US/` contains PNG files, `fastlane ios metadata` and `fastlane ios release` detect them automatically.
- To replace existing screenshots in App Store Connect:
  ```bash
  cd ios && bundle exec fastlane ios metadata overwrite_screenshots:true
  ```
- When `ios/fastlane/screenshots/` has no PNG files, `deliver` keeps `skip_screenshots: true` so existing App Store Connect screenshots are preserved.
