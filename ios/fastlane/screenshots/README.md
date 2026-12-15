# App Store Screenshots

Place localized marketing screenshots here so `fastlane ios metadata` and `fastlane ios release` upload them automatically via `deliver`:

```
ios/fastlane/screenshots/
  en-US/
    01_APP_IPHONE_67_home.png
    02_APP_IPHONE_67_plan.png
    03_APP_IPHONE_67_chat.png
    01_APP_IPAD_PRO_3GEN_129_home.png
```

## Notes

- When this folder contains no `.png` / `.jpg` / `.jpeg` files, `fastlane ios metadata` and `fastlane ios release` automatically set `skip_screenshots: true` so existing screenshots in App Store Connect are preserved.
- To replace existing screenshots in App Store Connect once final frames are added here, pass `overwrite_screenshots:true`:
  ```bash
  cd ios && bundle exec fastlane ios metadata overwrite_screenshots:true
  ```
- To capture raw UI test frames from the simulator, run `cd ios && bundle exec fastlane ios screenshots`.
