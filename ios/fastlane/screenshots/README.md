# App Store & App Review Screenshots

Automated screenshots are generated from deterministic mocked data (`LULL_MOCK=1`, fixed clock `2026-12-08T15:30` inside Nap 3's window so the sleep-zone bar is visible, dark appearance; the fastlane lane sets a `9:41` status bar, the 1.0.2 command `3:30`) by [`ios/LullUITests/AppStoreScreenshotTests.swift`](../../LullUITests/AppStoreScreenshotTests.swift) and orchestrated by `fastlane ios screenshots`.

## 1.0.2 listing set (one command)

The 1.0.2 App Store listing set comes from one command and the same inputs every run: the demo family in
[`ios/Lull/API/ScreenshotDemo.swift`](../../Lull/API/ScreenshotDemo.swift) (Arden, logged by Alex and Sam; no real records), the
authored planner-style re-plan in the same file, and a frozen 3:30 PM clock (`LULL_DEMO`, `LULL_SCREENSHOT=1`: the clock and the sky
stand still). Two runs give the same PNGs.

```bash
# from the repo root: 10 raw PNGs to ios/build/app-store-screenshots (or the folder you pass)
ios/scripts/app-store-screenshots.sh [OUT_DIR]
```

- iPhone 6.3" portrait, 1206×2622: `iPhone-6.3-01_Home`, `-02_ShortNap` (Home after the re-plan), `-03_Timeline` (free plan, who logged
  what), `-04_Stats`, `-05_History`.
- iPad 13" landscape, 2752×2064: `iPad-13-Landscape-01_Home`, `-02_QuickLog`, `-03_AskLull` (the approved hand-written exchange),
  `-04_Stats`, `-05_History` (the list and day summary, no entry open).
- It makes its own `lull-shots-*` simulators (dark, status bar at 3:30 PM) and deletes them, including any a stopped run left.
- `OUT_DIR` is never deleted: only its `iPhone-6.3-*.png` and `iPad-13-Landscape-*.png` are replaced, and `.`, `/` and your home folder
  are refused. `ios/scripts/app-store-screenshots.test.sh` checks this (CI runs it).
- The iPad status bar shows the wrong weekday ("Fri Dec 8"; 8 Dec 2026 is a Tuesday), a simulator quirk: cover or crop it in the
  composed finals.
- Raw PNGs only: captions are added in the composed finals, and nothing is uploaded to App Store Connect by this command.

## Generate Screenshots (fastlane, all devices)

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
   - Same test and demo family as the 1.0.2 set above, per device: iPhone `01_Home`, `02_ShortNap`, `03_Timeline`, `04_Stats`,
     `05_History`; iPad `01_Home`, `02_QuickLog`, `03_AskLull`, `04_Stats`, `05_History`.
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
