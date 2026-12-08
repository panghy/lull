# API the iOS app expects

Base: `https://lull.family/api`. JSON, ISO 8601 dates (with or without fractional seconds).
`Authorization: Bearer <device token>` on everything except `POST /auth/apple`.
A `401` signs the app out.

Sign in with Apple: for each sign-in the app makes a random raw nonce (32 bytes, base64url) and gives Apple its
SHA-256 as lowercase hex in `request.nonce`. Apple puts that hash in the identity token's `nonce` claim. The app
sends the raw value as `nonce` and the credential's authorization code (UTF-8 text) as `authorizationCode`. The server
should check that SHA-256 of `nonce` equals the token's `nonce` claim, and may exchange `authorizationCode` with Apple.
Both fields are optional; the app omits one if it has no value. Network errors queue writes locally and mark the plan "not refreshed".

This is what `Lull/API/APIClient.swift` calls. The spec (sections 5.x) does not fix paths, so this file
is the proposal; any mismatch with the server is a change to `HTTPAPIClient` only.

| Call | Request | Response |
|---|---|---|
| `POST /auth/apple` | `{ identityToken, nonce?, authorizationCode? }` | `{ token, memberId? }` |
| `GET /state` | – | `{ events: Event[], update: Update, serverTime? }` |
| `PUT /events/{id}` | `Event` (client UUID, idempotent) | `Update` |
| `DELETE /events/{id}` | – | `Update` |
| `GET /chat` | – | `ChatMessage[]` |
| `POST /chat` | `{ text }` | `ChatTurn` |
| `POST /questions/{id}/answers` | `{ answers: [{ itemId, option?, text?, skipped }] }` | `ChatTurn` |
| `POST /devices` | `{ apnsToken, platform: "iphone", build }` | 2xx |
| `GET /settings` | – | `Settings` |
| `PATCH /settings` | `{ model?, reasoning? }` | `Settings` |
| `PUT /settings/key` | `{ key }` | `Settings` |
| `GET /debug/calls` | – | `DebugCall[]` (last 50) |
| `POST /auth/signout` | – | 2xx |
| `DELETE /account` | – | 2xx |
| `GET /usage/today` | not used: `Settings.todayCostUsd` carries it | – |

Shapes (see `Lull/Models/DTO.swift` for the exact fields):

- `Event`: `id, type (sleep|breast|bottle|diaper|cue|stir|decision|note|status), start, end?, payload {string: string}, source, updatedAt, deleted`.
  Payload keys used by the app: diaper `kind`, bottle `ml` and `milk`, breast `side`, sleep `location`, cue `kind`, stir `level`, decision `choice` (plus `decisionId`, `sleepId` and `category` when known), note `text`, status `status`.
  A bottle logged from the Log sheet is a finished feed: `end == start` and payload `instant: "1"`.
- `Update`: `{ plan?, statusLine?, decision?, question?, activeStatuses? }`. `decision` and `question` are replaced on every update, so omit them when none is open.
- `Plan`: `rows[]` (`id, kind (nap|bedtime|dream_feed), earliest, likely, latest, hardLimit?, why?, gradient?`), `dayStart`, `status (fresh|shifted|flagged)`, `createdAt`.
  `gradient`: `cueFrom, idealDown, mustDownBy, canWakeFrom, shouldWakeBy, mustWakeBy, ladder[]`; ladder step `fromMin, toMin?, effort (real|light|minimal|none), steps[], limitMin?, then`.
- `Decision`: `id, text, actions[{ id, label, choice }], deadline?`; choices `waking_now, ten_more, let_sleep, putting_down, not_tired, feeding, skip`. The app answers a decision by writing a `decision` event (and a sleep or feed event when the choice changes state).
- `ChatMessage`: `id, kind (parent|model|work|receipt|question), text, createdAt, undo?, question?`. `undo` is `{ op: "delete", eventId }` or `{ op: "restore", event }`; the app applies it through the events API.
- `ChatTurn`: `{ messages[], update?, events? }`. `events` carries events the model wrote, so the cache matches at once.
- `Settings`: `keyMasked, creditLeftUsd, model, reasoning, todayCostUsd, toolSupport, shortlist[{ id, name }]`.

Push (APNs alert): `category` is `WAKE`, `PUT_DOWN` or `DREAM_FEED`. Action ids the app handles:
`WAKING_NOW, TEN_MORE, LET_SLEEP, PUTTING_DOWN, NOT_TIRED, FEEDING, SKIP`. Use `apns-collapse-id` to replace pending
nudges; the app's local backups use ids prefixed `local.` and are cleared after every successful sync.
Optional custom keys `decisionId` and `sleepId` in the push payload are copied into the `decision` event the action
writes. With `sleepId`, "Waking now" ends only that sleep. Before acting, the app pulls state for up to 5 s.
Send `content-available: 1` with every alert push (and `apns-push-type: alert`): the app then pulls state when the push
arrives while it is running or in the background. The app also pulls when an alert is shown while it is open.

How the app treats responses to queued writes (`PUT`/`DELETE /events/{id}`), independent of the routes:

- Any 2xx removes the write from the queue, even if the body does not decode.
- `DELETE` answered 404 or 410 counts as done.
- Other 4xx except 408, 425 and 429: the write is dropped (the server will never take it) and the parent sees a note.
  An event the server never accepted is then removed from the phone too.
- 401 signs the app out and clears the cache; the sign-in screen says how many unsent changes were lost.
  Offline: the queue stops until the next sync. 5xx, 408, 425 and 429: the write stays queued and later writes for other
  events still go out; the next sync tries it again.
- A pull does not wait for the queue to be empty. Events with a queued write keep their local copy, and so does an event
  written on the phone while the pull was out. The plan from such a pull is not applied until the queue is empty.
- A `DELETE` is skipped only if no `PUT` for that event was ever sent. After a `PUT` that timed out or got a 5xx, the
  app sends the `DELETE`, because the server may have stored the event.
- A pull treats the server copy as current for every event without a queued write. Deletes arrive as `deleted: true`;
  an event missing from a pull is kept.
