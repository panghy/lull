# API the iOS app uses

Base: `https://lull.family/api`. JSON, ISO 8601 times with milliseconds (the app reads them with or without).
`Authorization: Bearer <device token>` on everything except `POST /auth/apple`. A `401` signs the app out.

**The server is the source of truth for everything it has built:** [`server/README.md`](../server/README.md)
(panghy/lull PR #1). This file lists what the app calls, the rules the app applies to the answers, and, under
"Proposed", the routes the server does not have yet. `Lull/API/APIClient.swift` is the code.

## Built on the server

| App call | Route | Notes |
|---|---|---|
| Sign in | `POST /auth/apple` `{ identityToken, nonce?, authorizationCode?, timeZone? }` | The app reads `token` and `member.id`. |
| Pull | `GET /sync?since=<cursor>&limit=500` | `{ family, baby, events, cursor, hasMore }`. |
| Push | `POST /events` `{ events: [1 to 500] }` | `{ results: [{ id, status, event?, error? }] }`. |
| Edit | `PATCH /events/:id` `{ type, startAt, endAt, payload, updatedAt }` | `{ event }`; 404 `not_found` if the event is deleted or unknown, 409 `stale` with the stored `event`. |
| Delete | `DELETE /events/:id?updatedAt=<time>` | `{ event }`; 404 unknown, 409 `stale` with the stored `event`. |
| Register device | `PATCH /device` | `{ apnsToken, apnsEnvironment, platform, appBuild, toolManifest }`. |
| Sign out | `POST /auth/signout` | `204`. |
| Delete account | `DELETE /account` | `204`. |

Not called yet: `PATCH /baby` (onboarding).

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
`updatedAt`, `deletedAt?`. The server adds `babyId`, `memberId`, `createdAt`; the app ignores them. Ids are lower-cased
on the phone everywhere; a cache written by an older build is migrated when the app starts.

| Type | Payload the app writes |
|---|---|
| `sleep` | `location` (`crib`, `contact`, `stroller`, `car`). |
| `feed_breast` | `sides`: `["left"]`, `["right"]` or `["left", "right"]`. |
| `feed_bottle` | `milk` (`breast_milk`, `formula`), `offeredMl` and `takenMl` as numbers. The Log sheet has one amount: it is `takenMl`, and `offeredMl` is the same or more. |
| `diaper` | `kind` (`wet`, `dirty`, `both`). |
| `cue` | `kind` (a lower-case name). |
| `stir` | `level` (`stirring`, `fussing`, `crying`, `awake`). |
| `decision` | `choice` (see "Decision choices"), `promptId` (the id of the decision card or push, when known), and the extra fields `sleepId` and `category` (a nudge category), which the server keeps. |
| `note` | `text`. |
| `status` | `kind` (`teething`, `sick`, `travel`, `regression`). |

A finished feed has an `endAt`; a bottle from the Log sheet has `endAt == startAt`. A feed without `endAt` is in progress.
Payload fields the app does not know are kept when it edits an event.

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
release build), `platform: "iphone"`, `appBuild` (`1.0 (42)`) and `toolManifest`. The manifest is an empty list until the
tool list of spec 5.3 is defined. The app retries after a failure, after each sync and when it becomes active.

## Proposed: not on the server yet

The planner, chat, questions, settings and cost tasks will add these. The app already calls them. **A 404 is handled
calmly:** Home shows the events with no plan, Chat says it is not available yet, Settings says so, nothing signs the
app out and nothing is retried in a loop.

| Call | Request | Response |
|---|---|---|
| `GET /sync`, `POST /events` and `DELETE /events/:id` | as above | add `update` (and `serverTime` on sync) to the answer |
| `GET /chat` | – | `ChatMessage[]` |
| `POST /chat` | `{ text }` | `ChatTurn` |
| `POST /questions/{id}/answers` | `{ answers: [{ itemId, option?, text?, skipped }] }` | `ChatTurn` |
| `GET /settings` | – | `Settings` |
| `PATCH /settings` | `{ model?, reasoning? }` | `Settings` |
| `PUT /settings/key` | `{ key }` | `Settings` |
| `GET /debug/calls` | – | `DebugCall[]` (last 50) |

Shapes (see `Lull/Models/DTO.swift` for the exact fields):

- `Update`: `{ plan?, statusLine?, decision?, question?, activeStatuses? }`. `decision` and `question` are replaced on every update, so omit them when none is open. The app shows the plan from the last page of a pull and from a push answer, unless a write is still queued.
- `Plan`: `rows[]` (`id, kind (nap|bedtime|dream_feed), earliest, likely, latest, hardLimit?, why?, gradient?`), `dayStart`, `status (fresh|shifted|flagged)`, `createdAt`.
  `gradient`: `cueFrom, idealDown, mustDownBy, canWakeFrom, shouldWakeBy, mustWakeBy, ladder[]`; ladder step `fromMin, toMin?, effort (real|light|minimal|none), steps[], limitMin?, then`.
- `Decision`: `id, text, actions[{ id, label, choice }], deadline?`. The app answers a decision by writing a `decision` event (and a sleep or feed event when the choice changes state).
- `ChatMessage`: `id, kind (parent|model|work|receipt|question), text, createdAt, undo?, question?`. `undo` is `{ op: "delete", eventId }` or `{ op: "restore", event }`; the app applies it through the events API.
- `ChatTurn`: `{ messages[], update?, events? }`. `events` carries events the model wrote, in the server's event shape, so the cache matches at once.
- `Settings`: `keyMasked, creditLeftUsd, model, reasoning, todayCostUsd, toolSupport, shortlist[{ id, name }]`.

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
| `aps.alert` | `title` and `body`, the same words as the app's local backup nudges. |
| `aps.category` | `WAKE` (should wake, must wake), `PUT_DOWN` (must put down) or `DREAM_FEED`. |
| `aps.interruption-level` | `time-sensitive` for must put down and must wake, `active` for should wake and the dream feed. The app needs the Time Sensitive Notifications capability for the first. |
| `aps.sound`, `aps.thread-id`, `aps.content-available` | `default`, `lull`, `1`. |
| `decisionId` | `<plan row id>:<point>`, for example `nap-2:should_wake_by` (points: `must_down_by`, `should_wake_by`, `must_wake_by`, `dream_feed`). A decision card for the same point has the same id. The re-fire after "10 more min" carries the same id again. |
| `sleepId` | Only in `WAKE` pushes: the sleep event in progress. |
| `kind` | `must_put_down`, `should_wake`, `must_wake` or `dream_feed`. For logs; the app can ignore it. |

The server does not quiet pushes at night; night mode is the app's. The server acts on the `decision` event the app
writes: `ten_more` re-fires the prompt once, 10 minutes after the event's `startAt`; `let_sleep` stops the should-wake
prompts for that sleep and leaves one must-wake reminder; `not_tired` leaves one more "put him down". Send `promptId`
(the push's `decisionId`), `sleepId` and `category` as the app does now: the server uses them to find the prompt.
