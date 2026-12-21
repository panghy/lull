# API the iOS app uses

Base: `https://lull.family/api`. JSON, ISO 8601 times with milliseconds (the app reads them with or without).
`Authorization: Bearer <device token>` on everything except `POST /auth/apple`. A `401` signs the app out.

**The server is the source of truth for everything it has built:** [`server/README.md`](../server/README.md)
(panghy/lull PR #1). This file lists what the app calls, the rules the app applies to the answers, and, under
"Proposed", the routes the server does not have yet. `Lull/API/APIClient.swift` is the code.

## Built on the server

| App call | Route | Notes |
|---|---|---|
| Sign in | `POST /auth/apple` `{ identityToken, nonce?, authorizationCode?, timeZone?, device }` | The app reads `token`, `member.id` and `baby`. `device` is `{ platform, appBuild, toolManifest }` (no push token yet), so a phone that goes straight to Home gets the planner's tools. |
| Pull | `GET /sync?since=<cursor>&limit=500` | `{ family, baby, events, cursor, hasMore }`. |
| Push | `POST /events` `{ events: [1 to 500] }` | `{ results: [{ id, status, event?, error? }], update?, replanPending }`. Each stored `event` includes its monotonic integer `rev`, and `replanPending` (`true` \| `false`) says whether a follow-up re-plan is still pending (see `Plan.logRev` below). |
| Baby | `GET /baby` & `PATCH /baby` `{ name, birthDate, dueDate, feedingTypes, pronoun, dreamFeed }` (a partial body is fine, e.g. `{ pronoun }` or `{ dreamFeed }` alone) | `{ baby, replanAt? }`. Used by onboarding and Settings. `birthDate` and `dueDate` are calendar days (`YYYY-MM-DD`) in the phone's calendar; `feedingTypes` is any of `breast`, `formula`, `solids`. `pronoun` is `he`, `she` or `they`; the baby comes back with it, and `null` (an account from before the choice) reads as "they". `dreamFeed` is `"open"`, `"off"`, or `null` (`null` clears it and behaves identically to `"off"`; stored on the baby row): `"open"` tells the planner the parent is open to a dream feed if it helps (optional, not required), while `"off"` or `null` suppresses `dream_feed` plan rows (regular night feeds are still allowed). Toggling `dreamFeed` (`"open"` ↔ `"off"`/`null`) on a baby with an existing plan immediately drops any `dream_feed` row when turned off and schedules a follow-up re-plan (respecting debounce, lease, route deadline, and retry rules), returning `replanAt` so the app shows the planning light and pulls `GET /plan` when ready. Onboarding requires a pronoun choice; Settings and a one-time Home card change it. The app writes the dates with a Gregorian calendar in the phone's time zone, whatever calendar the phone uses, and sends `dueDate: null` when there is none (it clears a saved one). |
| Edit | `PATCH /events/:id` `{ type, startAt, endAt, payload, updatedAt }` | `{ event, update?, replanPending }`; `event.rev` is the new revision, and `replanPending` (`true` \| `false`) says whether a follow-up re-plan is still pending (see `Plan.logRev` below). 404 `not_found` if the event is deleted or unknown, 409 `stale` with the stored `event`. |
| Delete | `DELETE /events/:id?updatedAt=<time>` | `{ event, update?, replanPending }`; `event.rev` is the delete revision, and `replanPending` (`true` \| `false`) says whether a follow-up re-plan is still pending (see `Plan.logRev` below). 404 unknown, 409 `stale` with the stored `event`. |
| Register device | `PATCH /device` | `{ apnsToken, apnsEnvironment, platform, appBuild, toolManifest }`. |
| Sign out | `POST /auth/signout` | `204`. |
| Account & members | `GET /account` | `{ member, members[] }` (family-scoped, oldest first; each `{ id, displayName?, role }` where `role` is `"owner"` or `"caregiver"`). Family creators start as `"owner"`; invited members join as `"caregiver"`. Used to resolve `event.memberId` into "Logged by …" names and gate owner-only controls. |
| Set display name | `PATCH /account` `{ displayName }` | Updates only the signed-in member's own `displayName` (plain text, trimmed, 1–40 chars, no control chars). Returns `{ member, members[] }`. |
| Leave family | `POST /account/leave` | `204`. If other members remain, refuses with `409 owner_must_transfer` when the caller is the last `"owner"`; otherwise revokes the caller's Apple grant, removes only the caller's member row and devices (revoking sessions & push tokens), nulls their references, and pushes a sync (`membersChanged: true`). If the caller is the last member, revokes their Apple grant and deletes the family and all its data (same as `DELETE /account`). |
| Create invite | `POST /invites` | Owner only (`403 owner_required`). `201 { invite: { id, token, url, expiresAt } }`. Single-use 24-hour invite (`https://lull.family/join/<token>`). Only the SHA-256 token hash is stored. `409 family_full` at 6 caregivers; `429 rate_limited` over 10/hour per family. |
| Cancel invite | `DELETE /invites/:id` | Owner only (`403 owner_required`). `204`. Cancels an unused invite of the caller's family (`404 not_found` for unknown or other-family ids; `409 invite_used` if already accepted). |
| Preview invite | `GET /invites/:token/preview` | Unauthenticated (token is the capability). Returns `{ inviterName, babyNames }` and nothing else. `404 invite_not_found`, `410 invite_expired`, `410 invite_used`, `429 rate_limited` (30 / 15 min per IP). |
| Accept invite | `POST /invites/:token/accept` `{ leaveAndDelete? }` | Signed in with Apple. Moves the caller (and their signed-in devices) into the invited family as `role: "caregiver"` and returns `{ family, member, members[], babies[] }`. Refuses with `409 owner_must_transfer` if the caller is the last owner of a multi-member old family. If the caller's current family has any data, requires `leaveAndDelete: true` (`409 leave_confirmation_required` with `willDeleteOldFamily: boolean` otherwise); when leaving, deletes the old family only if the caller was its last member, else leaves it intact for remaining members. Single-use; `404 invite_not_found`, `410 invite_expired`, `410 invite_used`, `409 already_in_family`, `409 family_full` (max 6 caregivers), `429 rate_limited` (10 / 15 min per member & IP). Sends a family sync push (`membersChanged: true`). |
| Promote to owner | `POST /members/:id/owner` | Owner only (`403 owner_required`). `200 { member, members[] }`. Makes another family member an `"owner"` (idempotent if already an owner; `404 not_found` for unknown or other-family ids) and sends a family sync push (`membersChanged: true`). |
| Remove caregiver | `DELETE /members/:id` | Owner only (`403 owner_required`). `204`. Removes another member from the family, revoking all of their sessions and push tokens immediately, and sends a family sync push (`membersChanged: true`). A family always keeps at least one owner. `409 cannot_remove_self` for your own id; `404 not_found` for unknown or other-family ids. |
| Delete account | `DELETE /account` | `204`. Shares `POST /account/leave`, but is never blocked (App Store 5.1.1(v)): when other members remain and the caller is the last `"owner"`, automatically promotes the oldest remaining member to `"owner"` before revoking only the caller's Apple grant, removing only their member row and devices, keeping the family and other members' data intact, and pushing a sync (`membersChanged: true`). When the caller is the last member, revokes their Apple grant and deletes the family and all its data. |
| Funnel event | `POST /telemetry` `{ anonId, event, properties, appVersion?, osVersion? }` | `204`. One unlinked funnel event (`Telemetry.swift`): `anonId` is a random UUID kept on the phone and replaced at sign-out; the server stores it with the event and drops the session's family, member and device ids. A closed list of events whose properties are enums and booleans only (`server/lib/telemetry.ts`); body at most 4096 bytes; `429 rate_limited` over 60/hour per device; events are deleted after 90 days. Sent with only `Authorization` (no `X-Lull-Device` or `X-Lull-Baby`), a 5 s timeout, and dropped on any failure. Off in debug builds unless `LULL_TELEMETRY_TEST=1`, and against the mock server. |

The sign-in answer's `baby` tells the app whether the account is new: an empty profile (`name` is null) starts onboarding. The sync answer also carries `baby`.

### Sign in with Apple

For each sign-in the app makes a random raw nonce (32 bytes, base64url) and gives Apple its SHA-256 as lowercase hex in
`request.nonce`. Apple puts that hash in the identity token's `nonce` claim. The app sends the raw value as `nonce` and
the credential's authorization code (UTF-8 text) as `authorizationCode`; the server checks the nonce and may exchange the
code (it needs it to revoke the authorization when an account is deleted). `timeZone` is the phone's IANA name, for
example `Europe/Amsterdam`; the server uses it when it creates the family. A phone set to a plain offset
(`GMT+0100`) sends the `Etc/GMT-1` name, and one with no whole-hour offset sends `UTC`, because the server refuses a
name that is not an IANA name. Both nonce and code are optional: the app
leaves one out if it has no value.

### Events

The app uses the server's event: `id` (lower-case UUID), `type`, `startAt`, `endAt?`, `payload` (typed JSON), `source`,
`memberId` (UUID of the family member who logged the event, or `null` when created without a member; match against `GET /account` `members[]` to display "Logged by …"),
`rev` (monotonic integer revision bumped on every create, edit, and delete — the same revision `GET /sync`'s `cursor`
uses, returned on every event write response and sync/chat event so the app can compare it against `plan.logRev`),
`updatedAt`, `deletedAt?`, and for `sleep` events `plannedRow?` (a snapshot of the `PlanRow` — including `id`, `kind`,
`earliest`, `likely`, `latest`, `hardLimit?`, `why?`, `confidence?`, and `gradient` with both the pre-sleep put-down
zone and the wake zone — that was in force when the sleep started or was linked, preserved on the event after the sleep
ends and later plans drop its row; omitted on non-sleep events or sleeps logged with no matching plan row). The server
also adds `babyId` and `createdAt`. Ids are lower-cased
on the phone everywhere; a cache written by an older build is migrated when the app starts.

| Type | Payload the app writes |
|---|---|
| `sleep` | `location` (`crib`, `contact`, `stroller`, `car`), optional `note` (plain text, trimmed, ≤280 chars, no control chars). |
| `feed_breast` | `sides`: `["left"]`, `["right"]` or `["left", "right"]`, optional `note` (plain text, trimmed, ≤280 chars, no control chars). |
| `feed_bottle` | `milk` (`breast_milk`, `formula`), `offeredMl` and `takenMl` as numbers, optional `note` (plain text, trimmed, ≤280 chars, no control chars). The Log sheet has one amount: it is `takenMl`, and `offeredMl` is the same or more. Optional `followUp` (`all`, `less`, `none`): the answer to Home's "How did the bottle go?" card (LUL-81); an answer or its Undo (only it and the amounts change, the unanswered side is finished, `all` keeps the amounts, `less` keeps `offeredMl`, `takenMl` at least half of `offeredMl` before and after) makes no model call; any other `followUp` change re-plans (see server/README.md). |
| `diaper` | `kind` (`wet`, `dirty`, `both`), optional `note` (plain text, trimmed, ≤280 chars, no control chars). |
| `cue` | `kind` (a lower-case name). |
| `stir` | `level` (`stirring`, `fussing`, `crying`, `awake`), optional `details` (up to 8 lower-case slugs, max 32 chars each, owned by the app, e.g. `["crying", "rolling", "eyes_open", "talking", "hungry_cues", "fussing"]`), and optional `sleepId`. A stir is a moment during sleep and does not mean the baby is awake (the sleep stays in progress unless ended). |
| `settled` | Optional `sleepId` (UUID of the sleep this settle belongs to). Marks the baby back asleep after a stir (`startAt` = when settled); closes an open stir in the planner's context. When no `settled` follows a stir and knowing matters for the plan, the model may ask via `ask_question` ("Did \<name\> settle after the 1:20 stir?"). |
| `day_start` | `{}` (empty object; unknown fields kept). Marks that the parent ended the night and started the day at `startAt` ("Up for the day"). Immediately closes an open `plan.night` at `startAt` (including on reads via `nightByTheClock` / `settleNight`), sets `plan.dayStart` to `startAt`, and triggers a day re-plan from that time. |
| `decision` | `choice` (see "Decision choices"), `promptId` (the id of the decision card or push, when known), and the extra fields `sleepId` and `category` (a nudge category), which the server keeps. |
| `note` | `text`. |
| `status` | `kind` (`teething`, `sick`, `travel`, `regression`). |

A finished feed has an `endAt`; a bottle from the Log sheet has `endAt == startAt`. A feed without `endAt` is in progress.
Payload fields the app does not know are kept when it edits an event.

#### Starting a sleep while one is open (`X-Lull-Caps`, LUL-112)

A baby has at most one sleep in progress (a `sleep` with no `endAt`). The rule below applies to every write whose
result is an open sleep that was not open before it, while the same baby has another one: a push (`POST /events`)
that creates a new sleep with no `endAt`, and also one that opens a sleep again (a stored sleep pushed with
`endAt: null`, a deleted open sleep restored), and a `PATCH /events/:id` that removes the `endAt` ("Still asleep")
or turns another event into a sleep with no end. What the server does depends on the build:

- **`X-Lull-Caps`.** The iPhone app and the Watch app send `X-Lull-Caps: open-sleep-ask` on every request, from the
  build that can show the "when did \<name\> wake?" question. The value is a comma-separated list of capability tokens,
  so later capabilities join it (`open-sleep-ask, other-cap`); the server matches a token whatever its letter case and
  ignores tokens it does not know. Widgets, App Intents and older builds do not send the header.
- **With `open-sleep-ask`: `409` and nothing is stored.** The body has the usual error shape, with `openSleep`
  next to it; map `error.code == "open_sleep"` to the question and read the top-level `openSleep`:

  ```json
  {
    "error": { "code": "open_sleep", "message": "A sleep is already in progress. End it before starting a new one." },
    "openSleep": {
      "id": "<event id>",
      "start": "2026-12-08T19:10:00.000Z",
      "isNight": false,
      "expectedWakeAt": "2026-12-08T20:40:00.000Z",
      "startedBy": { "memberId": "<member id>", "name": "Sam" }
    }
  }
  ```

  `isNight`: the open sleep began as the night (its plan row is the bedtime row; without a row, the clock rule for
  its start). A night with no plan row of its own borrows the wake zone of a bedtime row of the same night (within
  18 hours of its start), for `expectedWakeAt` and for the end the server gives it. `expectedWakeAt`: when the plan expects it to end (the wake zone of its row: should-wake, else can-wake,
  else must-wake; else its planned length), or `null` when the plan says nothing. `startedBy`: the member who logged
  it (`name` is `null` without a display name; the whole object is `null` for an event with no member); compare
  `memberId` with your own to say "Sam started a nap at 2:10 PM". The whole push is refused, whatever else it holds.
  A push is applied as a whole and judged on what it leaves behind, so the order inside it does not matter:
  `[the open sleep with an endAt, the new sleep]` and the reverse are both stored, and
  `[a new sleep, the same sleep with an endAt]` opens nothing. A version that loses as `stale` does not count: if
  the push still leaves a second sleep open, it is refused. A repeat of a sleep the server already has is `unchanged`, never a 409. A `PATCH`
  that would open a second sleep gets the same 409. Two phones that start a sleep at the same moment:
  one is stored, the other gets this 409. So "woke earlier" can also be one push: the open sleep with its `endAt`,
  then the new sleep.
- **"Woke earlier".** `PATCH /events/:id` with the `endAt` the parent gives, then `POST /events` with the new sleep.
  An `endAt` equal to the new `startAt` is fine (back to back). The server answers `400` for an `endAt` before the
  `startAt`. Both may also go in one push, the ended sleep first.
- **Without the cap (older builds, widgets and App Intents, a Watch build without it): the new sleep is stored and
  the server ends the earlier one**, in the same transaction, at the new sleep's `startAt`, but no later than the
  start of the earlier sleep plus the top of the nap length for the baby's age (a night: its planned morning wake,
  or without one in the plan the top of the night length for the age), and never before its own start. So a nap
  from 2:10 PM that nobody ended, and a new sleep at 6:00 PM: the nap is stored as 2:10 to 4:10 PM for a
  three-month-old, not to 6:00 PM. The answer to that push, or to that `PATCH`, carries the closed sleep in
  `autoClosed: [Event]` (absent when nothing was closed); other devices get it with the next sync. When the other
  sleep starts before the one in progress (a back-dated sleep), the one in progress ends at its own start.
- **`endedBy: "auto"`.** A sleep the server closed this way carries `"endedBy": "auto"` in its event JSON, for every
  reader (`POST /events`, `PATCH /events/:id`, `GET /sync`, chat `events`): as a top-level key of the event, which is the one the app reads (it is
  also in `payload.endedBy`, where the server stores it). The key is absent on every other event. Its end is a guess: show it as
  approximate. The key belongs to the server: an edit that changes `endAt` (the parent fixes the wake-up) removes
  it, an edit of anything else keeps it also when the app does not send it back, and a client cannot set it. `payload` also holds
  `endedByAt`, the server's own note of when it closed the sleep; the app ignores it.
- **A real wake-up, or a delete, that waited offline.** While nothing but the server's close has written the sleep,
  a write with an older `updatedAt` (normally `stale`) still lands in two cases: one that brings an `endAt`
  different from the guess (a queued "woke at 3:00 PM"), and a delete (`deletedAt` in a push, or
  `DELETE /events/:id?updatedAt=`). Of the older write the server takes only that: the new `endAt` (and the mark
  goes), or the delete; never its `startAt`, `type` or `payload`. Once anyone has edited or deleted the sleep
  after the guess, an older write is `stale` again.
- **Ask Lull.** With the cap on the `POST /chat` request, "he's asleep" while a sleep is open logs nothing: the model
  is told about the open sleep and asks when the baby woke. Without the cap the sleep is logged, the earlier one is
  closed as above, and the turn has a receipt for each: "Ended nap 2:10–4:10 PM (the end is a guess)", which has no
  `undo` (the parent fixes the end in History), and "Logged sleep from 6:00 PM". The same holds for an edit by the
  model that opens a sleep again.

### How the app uses the answers

**Pull.** The app saves `cursor` and sends it as `since` next time. While `hasMore` is true it pulls again at once.
A pull does not wait for the write queue to be empty. The server copy is current for every event without a queued
write, and an event written on the phone while the pull was out keeps its newer local copy. Deleted events arrive
with `deletedAt` set.

**Which route a write uses.** A new event, an event the server may not have yet (its first push is still unconfirmed), and a
restore of a deleted event go through `POST /events`. An edit of an event the server already has goes through
`PATCH /events/:id`, so an edit cannot bring back an event another phone deleted: the server answers 404 `not_found`,
and the app removes the event from the phone (the next pull shows the delete). `PATCH` carries the whole content and
sends `endAt: null` for an event with no end. A `409 stale` brings the stored event back, like a delete.

**Push.** The queue sends the writes at its head together, in order, up to 500 events, and reads one result per event:

| `status` | The app |
|---|---|
| `created`, `unchanged`, `updated` | Removes the write. |
| `stale` | The stored event is newer: it replaces the phone's copy (unless a newer edit is queued), and the write is removed. This is not an error. |
| `rejected` | Removes that write only, tells the parent, and removes an event the server never accepted from the phone. For an event the server has, the app also clears its sync cursor, so the next pull brings the server copy back. |
| a status the app does not know | Keeps the write queued and tries again later; it is not treated as stored. |

- Each event's `updatedAt` is after its last one, even when the clock has not moved (a tie loses on the server).
- Only a whole push refused with **400 or 413** is sent again one event at a time, to find the event that is refused.
  Any other 4xx (403, 404, 405 from a firewall page, a missing route or a wrong address) is not the server's answer to
  an event: the writes stay queued, the parent sees the error, and nothing is deleted from the phone.
- A 5xx, 408, 425 or 429, or no network, leaves the writes queued. After a 5xx the events are sent one at a time, a
  failing event is left for the next flush, and the flush stops after three failures in a row. Offline stops the
  queue until the next sync.
- A delete sends the clock of the local delete as `?updatedAt=`. The clock is taken when the delete is queued, so an
  edit or a restore queued after it (which gets a later clock) cannot tie with it. `404` counts as done only when the body is the server's `not_found` error. `409 stale` means
  someone edited the event later: their version comes back. For an event the phone never had, the app sends no
  `updatedAt`.
- A `DELETE` is skipped only if no write for that event was ever sent. After a push that timed out or got a 5xx, the
  app sends the `DELETE`, because the server may have stored the event.
- A 401 signs the app out and clears the cache; the sign-in screen says how many unsent changes were lost.

**Device.** `PATCH /device` carries `apnsToken`, `apnsEnvironment` (`sandbox` for a debug build, `production` for a
release build), `platform: "iphone"`, `appBuild` (`1.0 (42)`) and `toolManifest`. The token and its environment are left out until the parent has allowed
notifications. **The manifest is how the planner knows what the app can do:** the server gives the model only the tools a
device lists, so without it there is no plan, no chat tools and no onboarding questions (409 `tools_missing`). The app
sends it in the `device` block of the sign-in, as soon as the baby is saved in onboarding (before the questions), on every
push-token registration, when Home opens, and when the app becomes active, once per account until a failure. The list, agreed with the planner (`shared/schemas/manifest.json`):
`update_plan@1`, `set_sleep_gradient@1`, `show_decision@1`, `ask_question@1`, `set_profile_fact@1`, `reply@1`,
`log_event@1`, `edit_event@1`, `delete_event@1`, `get_events@1`, `get_daily_summaries@1`, `get_profile@1`,
`get_age_reference@1`. The app retries a failed registration after each sync and when it becomes active.

### Apple Watch tokens (`/device/watch`, iPhone only)

Several Watches may be paired to one iPhone (LUL-43). Each Watch generates its own random `watchKey` (a UUID, kept in its own Keychain,
never synced) and sends it to the iPhone in `requestAuth` / `authAck`; the iPhone passes only that Watch-originated key on, never a
`WCSession.watchDirectoryURL` id.

- `POST /device/watch { appBuild?, watchKey? }` -> `201 { token, device }`. With `watchKey` it replaces only that Watch's token; without it
  (a legacy Watch) only key-less tokens. A sixth Watch evicts the least recently seen. `400` for a `watchKey` that is not a UUID, `429
  rate_limited` after 10 an hour.
- `DELETE /device/watch` -> `204`: ends all of this iPhone's Watch sessions. `DELETE /device/watch?watchKey=<uuid>` -> `204`: ends one;
  a present-but-empty or malformed `watchKey` is `400` and revokes nothing (never a blanket delete). Another iPhone's key matches nothing.
- A Watch token calling either gets `403 watch_scope_forbidden`. Signing the iPhone out ends every Watch (`ON DELETE CASCADE`).

## Proposed: not on the server yet

The planner, chat, questions, settings and cost tasks will add these. The app already calls them. **A 404 is handled
calmly:** Home shows the events with no plan, Chat says it is not available yet, Settings says so, nothing signs the
app out and nothing is retried in a loop.

| Call | Request | Response |
|---|---|---|
| `GET /babies` | – | `{ babies: Baby[], maxBabies: 4 }`: every baby in the family, oldest first (`createdAt`, then `id`), plus `maxBabies` (currently `4`) so the app can hide "Add baby" when at or above the cap. Each `Baby` carries `id, name?, pronoun?, birthDate?, dueDate?, feedingTypes[], dreamFeed? ("open" \| "off" \| null), colorIndex` (`0`–`3` for new babies, `0`–`7` for existing families, server-assigned lowest unused slot at creation, never changed when siblings are removed). |
| `POST /babies` | `{ id?, name?, pronoun?, birthDate?, dueDate?, feedingTypes?, dreamFeed? }` | Owner only (`403 owner_required`). `201 { baby }` (or `200 { baby }` returning the stored baby unchanged when retrying with an existing client `id` in the same family; `409 id_in_use` if `id` belongs to another family). Same field rules as `PATCH /baby`. Max 4 babies per family enforced atomically (`409 baby_limit`, `"A family can have up to 4 babies."`); existing families with more keep theirs but cannot add until below 4. Sends a family sync push. |
| `PATCH /babies/:id` | `{ name?, pronoun?, birthDate?, dueDate?, feedingTypes?, dreamFeed? }` | `{ baby, replanAt? }`; `404 baby_not_found` if unknown or in another family. Turning `dreamFeed` off (`"off"` or `null`) drops any `dream_feed` rows from the current plan immediately; any effective `dreamFeed` change (`"open"` ↔ `"off"`/`null`) on a baby with a plan also schedules a follow-up re-plan (same debounce, lease, route deadline, and retry rules as event writes) and returns `replanAt` so the app shows the planning light. Sends a family sync push. |
| `DELETE /babies/:id` | – | Owner only (`403 owner_required`). `204` (idempotent: repeating on an already-deleted, unknown, or other-family baby UUID returns `204` without deleting foreign rows or disclosing cross-family existence; `400 invalid_request` if `:id` is not a UUID). Hard-deletes the baby and cascades their events, profile facts, plans, planner state, questions, chat, and nudges (cancelling pending QStash jobs). Keeps `llm_call` rows (cost stays family-wide; no message content). Refuses deleting the family's last baby (`409 last_baby`). Sends a family sync push. |
| `GET /sync`, `POST /events` and `DELETE /events/:id` | as above | add `update` (and `serverTime` on sync) to the answer |
| `GET /chat` | – | `ChatMessage[]` |
| `POST /chat` | `{ text }` | `ChatTurn` (JSON), or SSE stream when `Accept: text/event-stream` is sent (see "Streaming chat" below) |
| `POST /questions/{id}/answers` | `{ answers: [{ itemId, option?, text?, skipped }] }`; optional header `X-Lull-Surface: home \| chat` (where the app shows the question; see `safetyOrigin`) | `ChatTurn` |
| `GET /settings` | – | `Settings` |
| `PATCH /settings` | `{ model?, reasoning?, preferByok? }` | Owner only (`403 owner_required`). `Settings` (includes `preferByok`). `preferByok` (LUL-7) is the Standard / Pro opt-in to the family's own OpenRouter key: `403 subscription_required` on Free, `400 invalid_setting` on BYOK. `preferByok: false` also deletes the stored key unless a BYOK downgrade is pending. `model`/`reasoning` answer `403 managed_tier_fixed_model` on Standard / Pro unless `preferByok` is on. |
| `GET /models` | `?q=` (optional) | `{ models: [{ id, name, provider, contextLength?, promptUsdPerMillion?, completionUsdPerMillion?, recommended }] }`: every model that can call tools, the recommended three first. The app fetches the whole list once when the picker opens and filters it on the phone (every word of the search in the id, name or provider); a 404 (older server) or no connection shows only `settings.shortlist`. `PATCH /settings` accepts any id of that list; `400 model_without_tools` and `400 unknown_model` show the server's words. `Settings.modelListed` false means OpenRouter dropped the model in use ("no longer offered"); absent means unknown. |
| `PUT /settings/key` | `{ key }` | Owner only (`403 owner_required`). `Settings` |
| `DELETE /settings/key` | – | Owner only (`403 owner_required`). Deletes the stored key and turns `preferByok` off in one step (Standard / Pro go back to Lull's included AI). `Settings` |
| `GET /debug/calls` | – | `DebugCall[]` (last 50): includes `promptTokens`, `completionTokens`, `reasoningTokens`, `cachedTokens`, `cacheWriteTokens`, `totalTokens`, `costUsd`, `estimated`, `latencyMs`, `outcome`, `tools`, `validation`. |
| `POST /onboarding/questions` | `{}` | `{ question: Question }`: one set of 3 to 6 items (`id`, `text`, `options[]`, `allowText`) the model writes for this baby, `expiresAt` = `askedAt` + 24 h. Applies to both first-baby onboarding and the Add-baby flow. Unless `baby.dreamFeed` is already set, the set includes a dream-feed question (tagged with stable item id `"dream_feed_preference"` and two options `["Open to it", "No dream feed"]`); answering it via `POST /questions/{id}/answers` deterministically updates `baby.dreamFeed` (`"open"` or `"off"`, while skipping leaves it `null`, which behaves like `"off"`) before the follow-up model turn runs and emits a `babiesChanged` sync push. A second call while the set is open returns the same set. 409 `no_key`, `tools_missing` (no `ask_question@1` in the manifest) or `no_birth_date`; 503 `model_unavailable`. |
| `GET /plan` | – | `Update` |
| `POST /plan` | `{ reason?: "onboarding" \| "manual" }` | `Update`: plan now, without the 20 s debounce. 200 whenever a key exists: if the model fails, the last plan comes back time-shifted (`status: "shifted"`), or with no earlier plan `plan` is absent and `statusLine` says so. 409 `no_key`, `tools_missing` (no `update_plan@1`) or `no_birth_date`. |

Shapes (see `Lull/Models/DTO.swift` for the exact fields):

- `Update`: `{ plan?, statusLine?, decision?, question?, activeStatuses?, replanAt? }`. `replanAt` is set while one more model call waits for the end of the server's 20 s debounce window or for an automatic retry due within 75 s after a transient plan failure (timeout / unavailable, with exponential backoff of 1 min, 3 min, 10 min before stopping until the next event; longer 3 min and 10 min backoffs are not advertised in `replanAt` until within 75 s so the planning light means "retrying now", and non-transient failures such as missing/invalid key, no credit, rejected model, or validation failures do not retry): the app pulls `GET /plan` 3 s after that time, counted on the server's clock (the `Date` header, or `serverTime` of a sync page), once, and only while no write is queued; the check is repeated when the answer arrives, and a late answer is dropped if a write was queued or a newer plan came meanwhile. Foreground `GET /sync`, `GET /plan`, and the nudge job (after sending the push) also run a due retry when called at or after its backoff time, resetting the retry state on success or when a new event arrives. An update with `replanAt` does not replace a plan the phone shifted itself (or a newer one) and keeps "updating" on. A waiting pull is cancelled only by an answer without `replanAt` that has a newer `plan.createdAt`: an unrelated or older answer leaves it. An update with its own `replanAt` replaces it, and a pull whose answer has yet another `replanAt` is repeated at most 12 times or 75 s (the planner re-arms `replanAt` every 5 s while a call runs). A failed or 404 pull is quiet. Every field of an update is read leniently: one that has an unexpected shape is dropped, a row that cannot be read is left out. `decision` and `question` are replaced on every update, so omit them when none is open. `statusLine` is not: a missing key keeps the line the app shows, an explicit `"statusLine": null` clears it (LUL-82/LUL-83), and a string replaces it. The app shows the plan from the last page of a pull and from a push answer, unless a write is still queued.
- `Plan`: `rows[]` (`id, kind (nap|bedtime|dream_feed|feed), earliest, likely, latest, hardLimit?, method? (bottle|breast), volumeMl? ({ min, max }), dueNow?, dueAt?, why?, gradient?, sleepEventId?, confidence?`, up to 24 rows), `dayStart`, `status (fresh|shifted|flagged)`, `note?` (shown on Home while `status` is `flagged`; LUL-110: always the one plain line "Some of today's times may be off. Check that recent sleeps and feeds are logged.", present exactly while `status` is `flagged` and absent otherwise, also for plans saved earlier. The bounds check's own words ("The wake window before a planned nap is 4 h. That is more than twice the top…") are never sent to an app: they stay on the server, with the stored plan and in the model's correction round. The app shows `note` as it comes, so builds already in the field show the plain line with no update), `likelyUnloggedSleep?` (`{ lastWakeAt }`, ISO; LUL-110: a sleep was most likely not logged. Present while the baby is awake by the log and the last logged wake (`lastWakeAt`: the end of the last logged sleep, or a `day_start` logged after it) is longer ago than the wake-window limit of the age (twice the top of the usual wake window: 2 h for a newborn, 6 h at six months) and less than 24 h ago; absent otherwise, never `null`. The server reads it from the log each time it sends the plan, so it can appear on a pull with no new plan (same `id`), and it is gone from the next `update` once a sleep is logged after `lastWakeAt` (a sleep in progress, or one that ended later; if that one is past the limit too, the field comes back with the new `lastWakeAt`). While it holds, the server measures the wake window before the next sleep from now and not from `lastWakeAt`, so a plan whose next sleep is soon stays `fresh` with no `note` and costs no correction call. A gap the model planned too long (after a recent wake, between two planned sleeps, or more than the limit from now) is still `flagged`. The app shows "No sleep logged since 8:40 AM. Log a nap ›" in the plan-note spot ("Log a sleep ›" when the wake shown is before today; both open the Sleep log). `lastWakeAt` decides only WHETHER the line shows (the 24 h age-out, and hidden once a sleep is logged after it); the time shown is the app's own last wake (the end of the last sleep in its log, the same as the ring's "Awake for"; else the plan's `dayStart`) when it has one, else `lastWakeAt`, and within 60 s of `lastWakeAt` the server's time is kept. The time is in the device's time zone and hour cycle: bare today, "yesterday at 8:40 PM", "Sat at 8:40 PM" for 2 to 6 calendar days back, "Dec 14 at 8:40 PM" for 7 or more (the month and day in the device's locale order, "14 Dec" in en_GB), without the flag icon; when the plan is also `flagged` for another reason, the flagged line keeps the spot. Additive and optional: older builds ignore it), `logRev` (non-negative integer; `0` on older rows), `createdAt`, `night` (`{ sleepEventId, startedAt, endedAt? }` or `null`; always present on a server that has it, read as absent on an older one). `logRev` is the highest `event.rev` for that baby (counting creates, edits, and deletions) that the planner turn saw when it prepared (read before loading events so it never overclaims an unseen write, plus any events the model wrote in that same chat turn; when a planner turn keeps the plan unchanged — e.g. a diaper, note, or cue — it advances the in-force plan's `logRev` in place; clock-only night updates preserve the previous `logRev`). Compare `plan.logRev` against the baby's latest write `event.rev` to ignore plans built before that write. On `POST /events`, `PATCH /events/:id`, and `DELETE /events/:id`, use `replanPending`: when `replanPending` is `true` (a debounced write, an older-event delete inside the debounce window, a late Undo whose event a saved plan had already seen, or an aborted batch with another surviving event), wait for the follow-up plan via `update.replanAt` with `logRev >= event.rev`; when `replanPending` is `false` and `update.plan.logRev >= event.rev`, the planner turn already finished inside the request (either saving a plan or advancing `logRev` in place); when `replanPending` is `false` and `update.plan.logRev < event.rev` on a `DELETE` (Undo), the Undo cancelled the pending or in-flight turn before it saved any plan, so the earlier plan never included the undone event and stands as-is (clear the pending write revision back to `update.plan.logRev`). `kind: "feed"` rows are optional predicted milk feeds (day or night, never solids/meals; stable ids such as `"feed-1"`, `"feed-2"`, `"feed-n1"`): `method` (`"bottle" | "breast"`) is optional, `volumeMl` (`0–500` ml, `min <= max`) is for bottle or dream feeds, `dueNow: true` (with `likely` pinned to `now`, `latest >= now`, and `earliest` kept at the original window start) marks an overdue feed whose predicted time passed with no feed logged yet so the app can show `"Feed now"` (optional `dueAt`, ISO, set by the server when it first promotes a feed: the time it was first due, before `likely` was pinned to now; the reminder is overdue at `dueAt + 15 min` and gone at `dueAt + 60 min`, or from `likely` when `dueAt` is absent (LUL-64); older builds ignore it; re-plans on logs, morning, and nudges keep an overdue feed at `now` with `dueNow: true` while awake until a feed is logged or the planner omits it; between re-plans the app can also treat a `feed` row as due now once `likely <= now` with no feed logged since `earliest`), `gradient` and `sleepEventId` are never set, regular feeds are never placed strictly inside a planned nap (an unstarted overdue nap does not block a `dueNow` feed at `now`), and no APNs alerts are scheduled for `"feed"` rows (`update_plan@1` stays backwards-compatible because older builds decode `PlanRow.kind` as a string and ignore unknown fields). `kind: "dream_feed"` rows (stable id `"dream-feed"`) are optional predicted feeds given while the baby stays asleep during night sleep: allowed inside the night sleep, never carry `dueNow`, and follow `baby.dreamFeed` (`"open"` lets the planner include one when helpful and explain why in `why`; `"off"` or `null` forbids and drops `dream_feed` rows while still allowing regular night `feed` rows). `why?` is one short plain-language sentence from the model explaining why that sleep or feed is placed there (leak-checked like other parent-facing text, shown on the future nap, bedtime, or feed card; omitted or absent on older rows). `night` is the night the model and the server decided: Home shows its night view exactly while it is open (no `endedAt`). A night waking (a sleep ending before the morning window with no `day_start`) never closes the night; if it runs past the morning window without a new sleep, the night ends at the window with `endedAt` and `dayStart` set to the waking time. An explicit `day_start` event ("Up for the day") closes an open night immediately at `day_start.startAt` and sets `dayStart` to it, even before `canWakeFrom` (and deleting `day_start` before the morning window re-opens the night). The app adds three things on its own clock: an open night with the baby up at or after its close time (the bedtime row's `gradient.canWakeFrom` when within 18 hours of the start, else 5:00 AM) shows the day; a sleep newer than the plan follows the same clock rule as the server until the next plan arrives; and an open night older than 18 hours is not trusted. Without the field the clock rule decides: a sleep opens the night from 5:00 AM back to the evening (from 75 minutes before the bedtime row's `likely`, or 18:30 with no bedtime row), a sleep that lasted under 20 minutes does not, and a night counts for 14 hours from its start. A sleep that began in the afternoon and is still going when the bedtime row's time comes (the first bedtime row after it began; 8 PM when there is none still ahead) is the night too, also with a plan whose `night` is null and that was saved before the bedtime, until he wakes. `sleepEventId` is the logged sleep a row is: the app matches a sleep to its row by it before it falls back to the nearest row by the clock that no other sleep has claimed (Home, the local time shift and the backup alerts).
  `gradient`: `cueFrom, idealDown, mustDownBy, canWakeFrom, shouldWakeBy, mustWakeBy, ladder[]`; ladder step `fromMin, toMin?, effort (real|light|minimal|none), steps[], limitMin?, then`.
- `Decision`: `id, text, actions[{ id, label, choice }], deadline?, pointAt?`. Times in `text` (and in `statusLine`) are written in the hour cycle the app sends (LUL-75): "4:55 PM" (`X-Lull-Hour-Cycle: h12`, or no header) or "16:55" (`h23`); a bare time with no AM/PM and no `pointAt` behind it is left as written. The app draws `pointAt` itself with `Fmt.time`. `pointAt` (ISO, optional) is the plan time the card is about. The server withdraws a card (omits it) once a newer plan moves or removes its row, and a card about a gradient point always has a deadline: by default its cap (the point + 30 min, or the must-wake time if later), never later than that cap. The app answers a decision by writing a `decision` event (and a sleep or feed event when the choice changes state).
- `ChatMessage`: `id, kind (parent|model|work|receipt|question), text, createdAt, undo?, question?, safety?, suggestion?, memberId?`. `memberId` (optional string, only on `parent` rows, only when the sender is known; returned by `GET /chat`) is the family member who sent the message: the app shows that member's name inside the bubble when it is another caregiver, never for your own messages. `safety: "doctor"` marks the "call your doctor" line: the chat always shows it as a plain warning card. It also comes in the answer to a question set (also a partial one) and in onboarding. `safetyOrigin` (optional, only on a doctor line, LUL-86) says where the words that triggered it were given: `"chat"` (a chat message), `"home"` (an answer on Home: `POST /questions/{id}/answers` with `X-Lull-Surface: home`, or with no or an unknown `X-Lull-Surface` header), or `"onboarding"` (an answer to the onboarding set, whatever the header). A question answered in the chat sends `X-Lull-Surface: chat`. Home shows the latest line (from the chat history, so also after a relaunch or from another phone) in a banner for a day or until it is dismissed (per message id) only when its `safetyOrigin` is `"home"`; onboarding shows it only for `"onboarding"`. A line stored before LUL-86 has no `safetyOrigin` and is shown in the chat only, except that the app gives an untagged doctor line in the answer to its own question the surface it sent (`home`, or `onboarding` for the onboarding set), so a server without LUL-86 still shows a Home or onboarding answer's line there. An older app ignores the field and keeps its own banner. `undo` is `{ op: "delete", eventId }` or `{ op: "restore", event }`; the app applies it through the events API. `suggestion` (optional string, only on `model` rows) is one short suggested follow-up prompt in the parent's voice (e.g. `"When should the next nap be?"`), persisted so `GET /chat` restores the latest suggestion across launches (default `"What can you do?"` when the thread is empty, rotating deterministically through a short set of defaults when the model omits or fails validation).
- `ChatTurn`: `{ messages[], update?, events?, suggestion? }`. `events` carries events the model wrote, in the server's event shape, so the cache matches at once. `suggestion` (`string | null`, optional for older servers) is the single suggested follow-up prompt for this chat turn (present in both JSON `POST /chat` and SSE `done.turn`; falls back deterministically to a short default such as `"What can you do?"`, `"How is today going?"`, or `"Log a feed for me"` when omitted or rejected by leak/safety validation).
- `Settings`: `keyMasked, creditLeftUsd, model, reasoning, todayCostUsd, toolSupport, shortlist[{ id, name }]`.

### Streaming chat (`POST /chat`)

Send `Accept: text/event-stream` on `POST /chat` (with the same `{ text }` JSON body and `Authorization`, `X-Lull-Baby`, and `X-Lull-Device` headers) to stream the reply as Server-Sent Events. Without `Accept: text/event-stream` (or with `Accept: application/json` or `*/*`), the response is unchanged (`200 application/json` with `ChatTurn`).

- **Pre-stream errors:** validation, auth, scoping, and readiness failures (`401 unauthorized`, `400 invalid_request`, `413 payload_too_large`, `404 baby_not_found`, `409 app_update_required`, `409 no_key`) return normal HTTP JSON error responses before opening the stream.
- **Stream response:** `200 OK`, `Content-Type: text/event-stream; charset=utf-8`, `Cache-Control: no-cache, no-transform` (Node runtime, `maxDuration = 120`). The stream opens immediately with a `: open` SSE comment frame so HTTP headers flush before the first model token, and sends `: ping` SSE comment keepalives every 15 s while the turn runs (both ignored by SSE parsers). All model calls on the server (plan, chat, onboarding, and compaction) stream from OpenRouter with a 20 s idle timeout and a 90 s overall turn cap (60 s for compaction), recording `idle_timeout` vs `total_timeout` in `llm_call.validation` on timeout. Chat turns (both streamed and JSON) omit the `reply` tool and have the model write its reply as plain assistant text so every provider streams `delta` tokens incrementally even when tool-call arguments arrive atomically (a pure Q&A turn stays one model call; a tool-calling chat turn takes one extra model call for the closing plain-text reply after tool results return). Text co-located with tool calls in the same step is held rather than streamed (including a brief 200 ms / 48-character opening hold on tool-enabled steps so short split-packet preambles never flash and reset), and plan bounds retries run right after tool steps before the reply step begins. Every event frame has `event: <name>` and one JSON `data: <json>` line followed by a blank line:

| Event | `data` JSON | Meaning |
|---|---|---|
| `delta` | `{ "text": "..." }` | Next parent-facing words of the reply (never model reasoning; leading whitespace is stripped before the first delta so the waiting `…` stays until real words arrive). |
| `work` | `{ "text": "..." }` | Optional short activity line (same text as `work` chat messages, e.g. `"Lull updated the plan"`). |
| `reset` | `{}` | Withdraw any streamed text so far (for example, the model followed streamed text with a tool call, triggered a repair/bounds/leak retry, failed mid-stream, or hit a safety guard). Return to the waiting `…` state. |
| `done` | `{ "turn": ChatTurn }` | Authoritative final turn, identical to the non-streaming `POST /chat` JSON response (including `turn.suggestion`). Replace the streamed bubble with `turn.messages` (including receipts with undo, work, questions, doctor safety cards) and apply `turn.update` and `turn.events`. |
| `error` | `{ "code": "...", "message": "..." }` | Unexpected server failure after the stream started. |

- **Leak, safety, and suggestion gating:** streamed text passes through a hold-back token buffer checked with the same internal-id (`findInternalLeak`), secret-key, `<name>` placeholder, and unsafe-advice guards before any `delta` leaves the server, and strips any trailing `Suggest: …` marker line incrementally so it is never streamed even partially (or stored in `message.text`). Internal ids, UUIDs, snake_case keys, and API keys are never streamed; if a check trips after clean text was already streamed, `reset` withdraws the prefix immediately and `done` carries the final checked reply. The extracted suggestion passes the same leak, secret-key, placeholder, and safety/medical checks before being returned in `turn.suggestion` and saved on the `model` message.
- **Unchanged semantics & disconnects:** event writes, `logRev`, the plan barrier, plan saving, `X-Lull-Baby` scoping, silent sync pushes, and idempotency are identical to non-streaming `POST /chat`. If the client disconnects mid-stream, the server stops writing SSE frames but keeps running the turn until it completes and saves (via Next.js `after()`), so the saved turn appears on the next `GET /chat` / `GET /sync`. If OpenRouter fails (outage, timeout, invalid key, no credit), the server saves the usual failure message and ends the stream with `done` (never leaving a partial reply behind).

### Hour cycle (`X-Lull-Hour-Cycle`, LUL-75)

The iPhone app sends `X-Lull-Hour-Cycle: h12 | h23` on every request it makes (not the Watch, which does not show these texts) (the device's 12/24-hour setting, `Fmt.hourCycle`). The server writes the clock times of the open decision card and the Home status line of every `update` (`GET /plan`, `POST /plan`, `GET /sync`, `POST /events`, `PATCH/DELETE /events/:id`, `POST /chat` and its streamed `done`, `POST /questions/:id/answers`) in that cycle: "4:55 PM" or "16:55", keeping marks such as "~", "≈", "**", "«»". No header, or any other value, is `h12` (older apps). The stored text stays 12-hour. Chat receipts (`ChatMessage` of kind `receipt`, in `GET /chat`, `POST /chat` and its streamed `done`, `POST /questions/:id/answers`) follow the header too (LUL-93). With `h23`: "Logged nap 14:10–15:05". With `h12` or no header: "Logged sleep from 2:10 PM" for a single time, "Logged nap 2:10–3:05 PM" for a range in one half of the day (AM/PM once), and "Logged nap 11:40 AM–12:20 PM" for a range across noon or midnight (AM/PM on both ends). Receipts are stored 24-hour and marked so; a receipt saved before LUL-93 has no mark and is sent as written (12-hour, no AM/PM) in both cycles. Model replies (`ChatMessage` of kind `model`, the streamed `delta` text and the `done` of `POST /chat`) follow the header of the `POST /chat` that asked for them (LUL-120): a time that says which half of the day it is is written in that cycle ("22:49" is "10:49 PM" with `h12` or no header; "3:45 AM" is "03:45" with `h23`), and the `ChatMessage` of the response and of `done` is the streamed text. The reply is saved as the model wrote it, whatever the header of the request that asked, and rewritten for every reader: `GET /chat` sends each saved reply in the cycle of the request that reads it, so two phones with different settings each see their own. A reply is cut at 4,000 characters as the model wrote it, before its times are rewritten, so the text sent can be a few characters longer. A bare time ("4:15"), a length of time ("2:30 h") and a time in a link or in inline code (`` `at 22:49` ``) are left as written; a time in a fenced code block is rewritten like the text around it. A bare start of a range takes its half of the day from the end: from an end with AM/PM ("9:30 to 11:00 AM" is "09:30 to 11:00" with `h23`), and from an end written 24-hour, which makes the start 24-hour too ("7:00 to 19:30" is "7:00 AM to 7:30 PM" with `h12` and "07:00 to 19:30" with `h23`). A dash at the start of a new line is a list mark, not a range.

The server also keeps the last value each device sent (`device.hour_cycle`, LUL-93; written when it changes, never cleared by a request without the header) and writes the time in a push to that device in it: see "What the server sends". A device that never sent the header gets 12-hour pushes ("Wake Milo by 4:00 PM"). After the setting changes on the phone, pushes follow once the app has made its next request.

### Multiple babies (`X-Lull-Baby`)

A family may have **1 to 4 babies** (existing families with more keep theirs but cannot add until below 4), each with an independent event log, profile facts, plan, planner state, questions, chat thread, and nudges. Which baby is shown on Home is chosen per phone.

- **Selecting the baby:** send `X-Lull-Baby: <baby UUID>` on every baby-scoped request (`POST /events`, `PATCH /events/:id`, `DELETE /events/:id`, `GET /sync`, `GET /plan`, `POST /plan`, `GET /chat`, `POST /chat`, `POST /onboarding/questions`, `POST /questions/:id/answers`, `GET /baby`, `PATCH /baby`, and imports).
  - **Header-less requests:** reads (`GET /sync`, `GET /plan`, `GET /chat`, `GET /baby`) without `X-Lull-Baby` fall back to the family's oldest baby (`createdAt`, then `id`). Header-less **writes** (`POST /events`, `PATCH/DELETE /events/:id`, `POST /plan`, `POST /chat`, `POST /onboarding/questions`, `POST /questions/:id/answers`, `PATCH /baby`, imports) work against the oldest baby while the family has 1 baby, and answer **`409 app_update_required`** (`"Update Lull to use more than one baby."`) once the family has 2 or more babies so an older build cannot write to the wrong baby.
  - **Removed or unknown baby (`404 baby_not_found`):** when `X-Lull-Baby` is not a valid UUID or does not belong to the caller's family (for example, another phone removed that baby), the server answers **`404 baby_not_found`** — distinct from `404 not_found` for a missing event or question. On `404 baby_not_found`, the app refetches `GET /babies`, switches to the first remaining baby, drops the removed baby's local cache and sync cursor, and shows a short notice. On `PATCH/DELETE /events/:id` and `POST /questions/:id/answers`, the target row must also belong to the selected baby (`404 not_found` otherwise).
- **Idempotency & cross-baby event ids:**
  - `POST /babies` accepts a client-generated `id` (UUID): retrying with the same `id` returns the stored baby unchanged (`200`), and the 4-baby cap (`409 baby_limit`, `"A family can have up to 4 babies."`) is enforced atomically under a family row lock. Deleting a baby frees a slot.
  - `DELETE /babies/:id` is owner-only (`403 owner_required`) and idempotent: deleting an already-deleted, unknown, or other-family baby UUID returns `204` without touching foreign rows (no cross-family existence oracle), and only the family's last remaining baby is refused with `409 last_baby`. Deleting a baby cannot be undone; `llm_call` rows are kept so family cost and `/debug/calls` stay accurate.
  - An event `id` that already exists under another baby is rejected (per-item `rejected` with `id_in_use` in `POST /events`, or `409` if checked singly) and is never moved across babies. The app's offline queue must send each queued event with **its own** baby's `X-Lull-Baby` header, not the currently displayed baby.
- **Stable baby colours (`colorIndex`):** every `Baby` DTO (in `GET /babies`, `POST /babies`, `PATCH /babies/:id`, `GET /baby`, `PATCH /baby`, `GET /sync`, and `POST /auth/apple`) includes `colorIndex` (integer `0`–`7`, read-only). At creation, the server assigns the lowest slot not currently used by the family's other babies (`0` for the first baby) and never changes it afterwards, so removing a baby never shifts the remaining babies' colours (and a baby added later reuses the lowest freed slot).
- **Sync & sign-in:** `GET /sync` keeps returning `{ family, baby, events, cursor, hasMore, update?, serverTime }` scoped to the selected baby; the app keeps a separate sync cursor per baby and reads the baby list from `GET /babies`. `POST /auth/apple` still returns the oldest baby as `baby` for older builds; multi-baby builds ignore it and use `GET /babies` plus their stored current baby.
- **Family-scoped routes (no `X-Lull-Baby`):** `POST /auth/apple`, `POST /auth/signout`, `PATCH /device`, `DELETE /account`, `GET/PATCH /settings`, `PUT /settings/key`, `GET /models`, `GET /debug/calls` (cost stays family-wide; no per-baby cost).
- **Background jobs after removal:** QStash nudge callbacks (`POST /api/jobs/nudge`) and deferred planner tasks (`runPendingReplan`, `after()` jobs) carry `babyId` and no-op with `200` if the baby has been deleted.

### Onboarding

The first-run flow after sign-in (spec section 7, no QR). The app keeps `onboardingPending` until it ends, so a phone
that is killed half way starts again at the baby step, with the facts the server already has. Whether today's back-fill was written is saved, so it is never written twice, and an account that already has a sleep today is not filled.

1. **Baby:** `PATCH /baby`.
2. **Key:** the parent taps "Connect with OpenRouter" (OpenRouter's OAuth PKCE flow: the app opens `openrouter.ai/auth` with `callback_url=https://lull.family/openrouter/callback` in `ASWebAuthenticationSession` using `.https(host: "lull.family", path: "/openrouter/callback")`, verified by `/.well-known/apple-app-site-association` so iOS intercepts the HTTPS return link directly without a hijackable custom URL scheme; the server page at that address is only a static fallback that never redirects; the app checks `state` and swaps the code + `code_verifier` for a key at `POST openrouter.ai/api/v1/auth/keys`) or pastes a key. Either way the app sends `PUT /settings/key { key }` and never stores the key. Settings has the same two ways to replace it.
   `PUT /settings/key { key }`. The server checks it with OpenRouter. The app reads `400 invalid_key` as "not
   accepted" (the text stays so a typo can be fixed), `503 openrouter_unavailable` as "OpenRouter cannot be reached" (retry),
   `503 encryption_unavailable` as a setup problem on the server (said so, not blamed on the parent), and a `404` as "the
   server cannot take a key yet": the parent may go on and add it in Settings later. The key is never kept on the phone.
3. **Model and reasoning:** `PATCH /settings { model, reasoning }`; the model list is `settings.shortlist`, and `model` is
   never null (the first shortlist entry until the parent picks). Reasoning is `off`, `low`, `medium` or `high`; onboarding
   offers `low`, `medium` (default) and `high`, and Settings accepts `off`. A model with `toolSupport: false` is warned about
   once. Errors: `400 invalid_request`, `400 unknown_model`.
4. **Questions:** `POST /onboarding/questions`, then `POST /questions/{id}/answers` with one answer per item (`option`, `text`
   or `skipped`); the app sends all items at once. Unless `baby.dreamFeed` is already set, the set includes a dream-feed
   question (`itemId: "dream_feed_preference"`, options `"Open to it"` and `"No dream feed"`) whose answer
   sets `baby.dreamFeed` deterministically (`"open"` or `"off"`; skipping leaves it `null`, which behaves like `"off"`) on the server before the follow-up model turn runs. The server turns the remaining
   answers into profile facts in one model turn (a long
   wait: the app allows two minutes). `409 question_closed` (expired, replaced or already done) means there is nothing left
   to send: the app goes on. Any failure to get the questions (404, 409, 503, no network) skips the step without an error:
   the questions come later in chat.
5. **Today:** last night and today's naps are written as plain `sleep` events with the normal writes (`POST /events`); a nap
   that is still going has no `endAt`. One optional free-text line is sent to `POST /chat` when that route exists.
6. **First plan:** `POST /plan { reason: "onboarding" }` after the events are written (the request may take a minute).
   Without a plan (404, 409, no network, or a 200 with no `plan`) the flow still ends: Home shows the events, and the plan
   comes with the next pull or push answer. `update.replanAt` (one more model call is scheduled) makes the app pull the plan, see `Update`.
7. **Notifications:** asked at the end, with a reason. Home asks once, only for an account that did not go through onboarding (a reinstall, a second phone). Settings has a row for it.

### Decision choices

The app and the model use one list. The server README shows other examples (`wake_now`, `ten_more_min`); this list is
the one the server and the planner should use for `decision.choice` and for the actions of a `Decision`:

`waking_now`, `ten_more`, `let_sleep`, `putting_down`, `not_tired`, `feeding`, `skip`.

## Push (APNs alert)

`category` is `WAKE`, `PUT_DOWN` or `DREAM_FEED`. Action ids the app handles:
`WAKING_NOW, TEN_MORE, LET_SLEEP, PUTTING_DOWN, NOT_TIRED, FEEDING, SKIP`. Use `apns-collapse-id` to replace pending
nudges; the app's local backups use ids prefixed `local.` and are cleared after every successful sync.
Optional custom keys `decisionId` and `sleepId` in the push payload are written into the `decision` event the action
makes (`decisionId` as `promptId`). With `sleepId`, "Waking now" ends only that sleep. Before acting, the app pulls
state for up to 5 s.
Send `content-available: 1` with every alert push (and `apns-push-type: alert`): the app then pulls state when the push
arrives while it is running or in the background. The app also pulls when an alert is shown while it is open.

### What the server sends

The server's nudges are built ([`server/README.md`](../server/README.md), "Nudges"). Each push has:

| Key | Value |
|---|---|
| `aps.alert` | `title` and `body`, the same words as the app's local backup nudges, apart from AM/PM on a 12-hour phone, until the app matches. The time in a title ("Wake Milo by …") is written in the hour cycle of the device the push goes to (LUL-93): `"4:00 PM"` for a device whose last `X-Lull-Hour-Cycle` was `h12`, or that never sent one, and `"16:00"` for `h23`. When a family has 2 or more babies, `title` leads with the baby's name (`"Mia: Wake her by 1:40 PM"`, `"Mia: Put her down now"`, `"Mia: Dream feed"`), falling back to `"Baby: …"`, `"Baby 2: …"`, etc. (by creation order) when babies have no name (or a name over 20 characters); single-baby families keep today's wording. |
| `aps.category` | `WAKE` (should wake, must wake), `PUT_DOWN` (must put down) or `DREAM_FEED`. |
| `aps.interruption-level` | `time-sensitive` for must put down and must wake (`must_put_down` fires only while awake and when no real sleep belonging to that row is running, already ran across `mustDownBy`, or—for a nap row—started at or after the row's cue, and `must_wake` only while the sleep still runs, including after the re-plan-first step), `active` for should wake and the dream feed (and local prepare reminders). The app declares the `com.apple.developer.usernotifications.time-sensitive` entitlement. |
| `aps.sound`, `aps.thread-id`, `aps.content-available` | `default`, `lull`, `1`. |
| `babyId` | UUID of the baby this alert is about, so tapping the alert switches the app to that baby. Silent sync pushes (`kind: "sync"`) carry `babyIds` (array of affected baby UUIDs coalesced across the 5 s window) and `babiesChanged: true` when a baby was added, edited, or removed so other phones refetch `GET /babies`. |
| `decisionId` | `<plan row id>:<point>`, for example `nap-2:should_wake_by` (points: `must_down_by`, `should_wake_by`, `must_wake_by`, `dream_feed`). A decision card for the same point has the same id. The re-fire after "10 more min" carries the same id again. |
| `sleepId` | Only in `WAKE` pushes: the sleep event in progress. |
| `kind` | `must_put_down`, `should_wake`, `must_wake` or `dream_feed`. For logs; the app can ignore it. |

The server does not quiet pushes at night. The server acts on the `decision` event the app
writes: `ten_more` re-fires the prompt once, 10 minutes after the event's `startAt`; `let_sleep` stops the should-wake
prompts for that sleep and leaves one must-wake reminder; `not_tired` leaves one more "put him down"; `skip` silences
"put him down" (and the dream feed). Send `promptId`
(the push's `decisionId`), `sleepId` and `category` as the app does now: the server uses them to find the prompt.

### Silent sync push

To keep a family's other phones up to date while open or in the background, the server also sends a silent background
push (`apns-push-type: background`, `apns-priority: 5`, `apns-collapse-id: sync`) after an event is created, edited,
or deleted (`POST /events`, `PATCH /events/{id}`, `DELETE /events/{id}`), after a new plan is saved, after a chat
turn or question answer saves, after a baby is added, edited, or removed (`POST /babies`, `PATCH /babies/{id}`,
`DELETE /babies/{id}`, `PATCH /baby`), or after a family member joins, leaves, is removed, or is promoted (`POST /invites/{token}/accept`,
`POST /account/leave`, `DELETE /account`, `DELETE /members/{id}`, `POST /members/{id}/owner`):

```json
{
  "aps": { "content-available": 1 },
  "kind": "sync",
  "babyIds": ["<baby UUID>"],
  "babiesChanged": true,
  "membersChanged": true
}
```

`babyIds` lists the affected baby UUIDs coalesced across the 5-second window, `babiesChanged: true` is present
when a baby was added, edited, or removed so other phones refetch `GET /babies`, and `membersChanged: true` is
present when a caregiver joined, left, or was removed so other phones refetch `GET /account`.

Associated Domains (`/.well-known/apple-app-site-association`) includes `/join/*` in `applinks` alongside `/openrouter/callback` so scanning a caregiver QR code opens Lull directly (with a static fallback page at `/join/<token>` that never reflects the token if Lull is not installed).

There is no `alert` or `sound`. The app sends an `X-Lull-Device` request header containing either its registered
device id or its APNs push token; the server skips that device (falling back to the authenticated session's device if
the header is absent or does not match a device in the family) and pushes only to the family's other devices with an
APNs token, sending nothing when the family has only one device. Background re-plans with no originating device notify
all of the family's devices. Pushes are coalesced per family to a 5-second window (a leading push on the first change
plus one trailing push at the end of the window if more changes arrived inside it), and invalid tokens are dropped just
like alert nudges. On arrival, the app pulls state (`GET /sync` and chat as needed). Apple throttles background pushes
on busy days, so the app must still pull on foreground rather than relying on silent pushes alone.
