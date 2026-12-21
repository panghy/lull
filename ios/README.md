# Lull for iOS

The iPhone app: Swift 6, SwiftUI, SwiftData. Minimum iOS 26.

| Thing | Value |
|---|---|
| Bundle id | `baby.lull.app` (home screen name "Lull") |
| Builds | Local Xcode archive, then internal TestFlight |
| Project | Generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) |
| Fonts | Fraunces and Inter (SIL OFL), bundled in `Lull/Resources/Fonts` |

## Build and test

```bash
cd ios
xcodegen generate
xcodebuild test -scheme Lull -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO
```

`LullTests` holds unit tests (home state, time-shift, stirs, offline queue, notification actions, chat receipts).
`ReviewFixTests` holds regression tests for the review fixes (rejected writes, sign-out safety, stale notification actions, backup nudges).
`LullUITests` holds the XCUITest smoke flows (log, cue, edit across midnight, chat with receipt and Undo).

`PlannerFixesTests` decodes the planner's real answers (`Fixtures/planner-responses.json`, made by `contract/dump-planner.test.ts` run inside the planner's checkout) and tests the pull chain, the doctor banner and the server clock. `PlannerFieldsTests` holds the planner's fields (`replanAt` pulls, the doctor line, `plan.note`, `rows[].sleepEventId`, reasoning `off`).
`NightModeRemovedTests` holds what is left of night mode: every backup alert is as in the daytime, and the old night settings are removed from `UserDefaults`.
`OpenRouterConnectTests` holds "Connect with OpenRouter" (PKCE, the callback, the exchange, errors, the key is not kept on the phone).
`OnboardingTests` holds the first-run flow (baby, key, model, questions, back-fill, first plan, notifications); the UI tests
`testOnboardingFromSignInToHomeWithAPlan` and `testOnboardingWithNoPlannerYetStillReachesHome` run it against the mock server.
`MultiBabyStoreTests` holds several babies (`X-Lull-Baby` on scoped requests, each baby's cache and cursor, the queue sending each write with its own baby, the switch, `baby_not_found`).
`BabiesSettingsTests` holds Settings → Babies (the rows, the card: edit, make current, remove; adding a baby scoped to the new baby).
`BabySwitchTests` holds switching on Home (the switcher's states, the toast with Undo), alerts that switch to their baby, and the sync push pulling the babies it names.
`ServerContractTests` holds the contract with the real server (README examples, the wire through a stubbed `URLSession`,
sync paging, push results, delete clocks, the routes the server does not have yet). `AppleSignInTests` covers the nonce.

## Upload to TestFlight & App Store (Fastlane)

App Store metadata, TestFlight uploads, and App Store releases are version-controlled under [`fastlane/`](fastlane/README.md). From `ios/`:

```bash
bundle install
bundle exec fastlane ios validate       # check metadata limits, secret hygiene, and Ruby syntax
bundle exec fastlane ios metadata       # sync App Store Connect metadata (+ screenshots when present)
bundle exec fastlane ios beta           # run LullTests, archive, verify IPA, upload to TestFlight
bundle exec fastlane ios release        # upload binary + metadata to App Store Connect (no auto-submit)
```

See [`fastlane/README.md`](fastlane/README.md) for App Store Connect API Key setup and optional environment variables.

## Upload to TestFlight (Xcode Organizer)

Prerequisites: Xcode 26 or later, XcodeGen (`brew install xcodegen`), and the developer account signed in to Xcode.

1. `cd ios && xcodegen generate`, then open `Lull.xcodeproj`. The team (6947A73B2N), the bundle id and automatic signing are in `project.yml`; Xcode must be signed in to the developer account (Settings > Accounts).
2. Pick the Lull scheme and "Any iOS Device (arm64)", then Product > Archive. Archive uses the Release configuration: push `production`, no mock server, `https://lull.family/api`.
3. In the Organizer (Window > Organizer > Archives): Distribute App > TestFlight & App Store > Distribute (upload). Let Xcode manage signing (it sets `aps-environment` production when it re-signs for distribution). Check the build number shown in the Organizer before you upload.
4. The build appears in App Store Connect > TestFlight after processing; add it to the internal group "Family".

The version is `MARKETING_VERSION` (1.0) in `project.yml`. The build number is set automatically when a Release build runs (UTC time, `yymmddHHMM`), so every archive is unique and rising. The Debug build is not touched.

## Check against the server's own schemas

The server is not changed by the app. To check the app against its zod schemas, write what the app sends to a file,
then run [`contract/wire.test.ts`](contract/wire.test.ts) in the server (the steps are at the top of that file):

```bash
cd ios && TEST_RUNNER_LULL_WIRE_OUT=/tmp/lull-wire.json xcodebuild test -scheme Lull \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:LullTests/ServerContractTests/testWireFixturesForTheServerCheck
cp contract/wire.test.ts ../server/test/ios-wire.test.ts
cd ../server && LULL_WIRE_FILE=/tmp/lull-wire.json pnpm vitest run test/ios-wire.test.ts
```

## Mock server

Set `LULL_MOCK=1` in the launch environment to run against a scripted in-app server and an in-memory cache.
It follows the real server's events, sync, push, delete and device routes (revision cursor, per-event push results,
one clock per event, the server's payload rules) and also answers the proposed routes in `API.md`.
Other switches: `LULL_NOW=2026-12-08T14:10` (fixed clock), `LULL_DECISION=1`, `LULL_QUESTION=1`,
`LULL_OFFLINE=1`, `LULL_ONBOARDING=1` (signed out, a new account with no key, events or plan: the first-run flow),
`LULL_PLAN_NOTE=text` (the plan is flagged with that note), `LULL_UNLOGGED_SLEEP=1` (the plan says a sleep looks unlogged since a wake 5 h 30 min before the mock clock: Home's dim "Log a nap" line), `LULL_MISSING_ROUTES=settings,onboarding,plan,chat` (those proposed routes answer 404, as the server does today), `LULL_SEED_CHAT=1` (`long`: a thread taller than the screen), `LULL_BABIES=2` (a family with two babies, Theo and Mia, each with their own day), `LULL_FEED_PREDICTIONS=1|due` (a predicted bottle in 25 min and a breast feed in 2 h; `due`: the bottle is overdue), `LULL_RING_FEEDS=1` (three close feeds and a diaper: one mixed "…" marker on the ring), `LULL_PARTNER=1` (a second member, Sam, logged the 10:58 bottle with a note; with `LULL_RING_FEEDS=1`), `LULL_OPEN_NIGHT=1` (before 6 AM, the seeded night is still going), `LULL_FAIL_MODEL_SAVE=1` (the first model save fails, to see the banner in the picker), `LULL_CHAT_STREAM=1|reset|slow|drop` (the chat reply streams, slowly: the dots, then the words; `reset`: words are withdrawn and the dots return; `slow`: the dots stay 12 s; `drop`: the connection drops and the saved turn is pulled), `LULL_SHEET=log|chat|settings|list` (open a sheet at launch).

## Layout

| Folder | What lives there |
|---|---|
| `Lull/Models` | Wire types (`DTO.swift`) and the SwiftData cache (events, queued writes, blobs) |
| `Lull/API` | `APIClient` protocol, HTTP client, mock client, Keychain session |
| `Lull/Store` | `AppStore` (cache, offline queue, sync) and domain logic (home state, time-shift) |
| `Lull/Home`, `Log`, `Chat`, `Settings` | Screens |
| `Lull/Notifications` | Actionable categories, local backup nudges, APNs registration |

The API contract the app codes against is in [`API.md`](API.md).
