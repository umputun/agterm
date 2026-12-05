# Phone push notifications

## Overview
- A paired iPhone gets a notification when a session on one of its hosts needs the user: a held agent question or a
  session going `blocked`, while nobody views that pane on a Mac in use and the phone does not have it open.
- Today a held question shows only while the agterm app is open on the phone. iOS suspends a backgrounded app and its
  ssh connection, so the phone can learn of nothing until the user opens the app.
- A push to a closed app has to go through Apple's push service (APNs), signed with the app's Apple push key. That key
  cannot ship inside agterm, so a small relay holds it: hosts send the relay a short signal, the relay asks APNs to
  deliver it. Question text, answers and terminal content never leave the ssh connection.
- The core stays agent-agnostic: the trigger is agterm's own hold (`ask.agent`, fed by any agent's question hook) and
  the generic `blocked` status every agent's status hook posts. No agent is named in the core, the relay or the text.

## Context (from discovery)
- `agtermCore/Sources/agtermCore/HeldQuestions.swift`: the hold book both hosts share; `hold` is where a question
  starts waiting for the phone, `admits` the "nobody views it" rule.
- `agtermCore/Sources/agtermCore/AppStore+Status.swift`: the status write; a transition into `blocked` is already
  detected there (`wasBlocked`).
- `agtermCore/Sources/agtermCore/AuthorizedPhones.swift`: paired phones, one `authorized_keys` line each with the
  phone's uuid; removal is `remove(_:)`.
- `agtermCore/Sources/agtermctlKit/PhoneCommands.swift`, `QuestionCommands.swift`: the phone-facing commands.
- `agterm/Control/ControlServer+HeldQuestions.swift`, `agtermCore/Sources/AgtermServerKit/ServerActions+HeldQuestions.swift`:
  the Mac and agterm-server adapters, each with its own "is the pane viewed" check on a 2 s sweep.
- `ios/App/Hosts/Pairing.swift`, `ios/App/Connection/*`: pairing and the ssh link on the phone.
- agterm.com is a Cloudflare zone on the Free plan; the account has no Workers Paid subscription, so the relay runs on
  Workers Free (100,000 requests a day, 10 ms CPU each; over the cap requests fail, nothing is billed).

## Decisions carried from the draft
The iPhone plan (`docs/plans/completed/20261201-ios-app.md`) made these push decisions:

| Decision | Status | Reason |
|----------|--------|--------|
| Push through a relay, later plan | changed | now, on this branch: the app is not to merge without it |
| Relay in its own repo | changed | `push-relay/` in this repo, so phone, hosts and relay ship and review in one PR |
| Generic push, no answer buttons read off the screen, no text plus Return as approval | kept | the push only says something needs you; answering stays in the app over ssh |

## Development Approach
- **testing approach**: Regular (code first, then tests), the project's convention
- complete each task fully before moving to the next; every task carries its own tests
- all tests must pass before the next task starts; update this plan when scope changes
- each finished task commits locally on `ios-app` once its gates pass and Codex cleared it

## Testing Strategy
- **relay**: `node --test` unit tests over the Worker module with a stub `fetch`; Web Crypto is Node's own.
- **core**: Swift Testing / XCTest in `agtermCoreTests` and `AgtermServerTests` with an injected sender and clock.
- **Mac app**: a targeted hosted test for the adapter's view check; the full `make test-app` runs once at the end.
- **phone**: `ios/Tests` with a stub registrar; the notification look is checked on the simulator with
  `xcrun simctl push` before tests are written.

## Solution Overview
- **Relay** (`push-relay/`, a Cloudflare Worker on `push.agterm.com`, workers.dev and preview URLs off):
  - Only a genuine agterm app gets a registration, through Apple's App Attest (decided 2026-12-04): app-attested
    enrollment with bounded replay, since Apple's one-time challenge and increasing-counter checks need relay state.
    - `GET /challenge` returns a stateless challenge: a timestamp and random bytes with an HMAC under a relay-only key,
      valid 5 minutes.
    - `POST /attest {keyId, attestation, challenge}` checks, by Apple's published steps: the certificate chain to
      Apple's App Attest root CA (bundled); the nonce from the challenge hash; the SHA-256 of the leaf certificate's
      X9.62 public point equal to `keyId`; the RP ID hash of `H7K73622CK.com.umputun.agterm.iphone` (read from the
      TestFlight archive's entitlements); the production `aaguid`; counter 0; the credential id equal to `keyId`. It
      returns an app credential: the attested public key sealed under the relay key, with no expiry. It stays valid
      while the key works on the phone and the relay's seal key is unchanged, so it is made once per install.
    - `POST /register {credential, clientData, assertion}` carries `clientData` as a JSON string: its UTF-8 bytes are
      exactly what the phone hashed, and its text is JSON with `v` 1, `op` "register", `challenge`, `token` and `host`.
      The relay hashes those bytes, checks Apple's DER ECDSA signature over the nonce with the sealed public key, the
      RP ID hash, a counter above 0 and a valid challenge, then parses that same text and takes challenge, token and
      host only from it. A caller needs an app-signed assertion to mint a registration; the same assertion replays only
      inside its challenge's 5 minutes. It returns a registration for that one phone-host pair: token, host id and
      expiry sealed under the relay key.
    - Authenticator data is parsed in both layouts, without and with the iOS 27 extensions. The signed launch category
      and bundle version, when present, must be TestFlight (2) or App Store (4) and any version; phones before iOS 27
      carry neither and pass on the other checks.
    - A replayed assertion inside the challenge's 5 minutes mints the same scope and the same expiry: 30 days from the
      challenge's issue time, never from the time of minting. App Attest proves who signed the token, not that APNs
      issued it to that installation.
    - Challenges, app credentials and registrations are distinct sealed purposes; every public request is size-capped
      before any CBOR or certificate parsing.
  - `POST /push {registration, hostName, sessionName, window, session, pane, question?, expiresIn}` validates names
    (length caps, no control characters) and ids (UUIDs) separately, caps `expiresIn`, builds the alert
    `<host>: <session> needs you` itself and sends it with `apns-collapse-id` = session id; the payload carries the
    sealed host id and the routing ids. Senders never supply free text.
  - Nothing token-bearing appears in a public request URL; the upstream `/3/device/<token>` URL is never logged.
  - Production APNs and production App Attest only, so TestFlight and App Store builds; Debug builds are checked with
    `xcrun simctl push` (the simulator supports neither).
- **Phone**: iOS's notification prompt right after the first host is added. It keeps one wanted state per host (set
  with a registration, or clear) and delivers it on the next connected ssh link to that host, one update at a time;
  the host's confirmation acknowledges only the exact update sent, so a newer wanted state stays pending; the wanted state changes on a host add, a token change, a permission change seen at launch or foreground,
  and the relay registration nearing expiry. Existing pairs get theirs on the first connect after the upgrade. Tapping an alert routes by ids, never by names (Tap and expiry below).
- **Hosts** (Mac and agterm-server, shared agtermCore code): a `PhonePush` book keyed by the phone's pairing key,
  reconciled against the managed `authorized_keys` entries before every send, sends at most one push per waiting
  episode, off the control path with a bound.

## Enrollment
- Trust model: a phone line is `restrict,pty` with no forced command, so every paired phone already has a shell as the
  host user and can write any file of that account. A per-phone proof inside agterm cannot raise that bound, so the
  book does not try to authenticate one phone against another.
- `phone push --key <public key>` (registration on stdin) files the registration under the phone's own public key,
  which the phone always knows; the host refuses a key that is not a managed phone entry. `--clear` drops that key's
  entry. Existing pairs enroll the same way, with no re-pairing and no Face ID prompt beyond the dial's own.
- Before each send the book drops entries whose key is no longer a managed phone, so removal from the CLI or Settings
  outside the host process stops pushes at once on that host.
- A terminal APNs answer (`410 Unregistered`, bad token) clears only the registration that received it, compared by
  value, so a late error cannot erase a newer registration.

## Push decision
- One push per waiting episode per session, matching what the list shows: one status and one question per session
  (`catalogQuestion(forSession:)` exposes the first hold). The episode starts at the session's first hold or first
  transition into `blocked`, and ends when the session has no hold and is not blocked; a hold or `blocked` moving to
  another pane of the same session stays in the episode. The question hook's own `blocked` right after its hold is
  the same episode, so it sends nothing more. The alert names the question the catalog exposes.
- Sent only when the pane is not viewed (the host's existing view check) and no phone has it open (presence), read as
  separate predicates; `HeldQuestions.admits` is not reused, since it refuses an already-held pane.
- Origin only: a status mirrored from another host never pushes. Phone-reachable panes only: a primary or split pane of
  a live session; scratch, overlay, held-exit and ended panes never push.

## Tap and expiry
- The payload carries the phone-local host id from the seal, plus the origin window, session, pane and the held
  question id when there is one.
- A tap connects, waits for a fresh catalog, then: the session's catalog question, when it still has the alert's id,
  opens the existing question sheet from the list (opening the terminal would hand the question back first). An alert
  with no question id shows the session's current question sheet when it has one, and otherwise opens the session.
  An older question id, an ended target or a removed host leaves the user on the list.
- `apns-expiration` is the hold's deadline, or 10 minutes for a blocked status; delivery is best effort.
- On each fresh catalog the app removes delivered alerts whose item no longer applies.

## Security
- **Untrusted input**: anyone can call the relay, but only a genuine agterm app on real Apple hardware passes App
  Attest, so a script cannot mint registrations. The Free plan's one rate limiting rule on all relay routes
  runs before the Worker and cuts a single-source flood; a distributed flood can still use up the account's 100,000
  daily Worker requests, which stops pushes for the rest of the UTC day and bills nothing. The Worker also caps sends
  per APNs token (taken from the opened seal, so a fresh registration does not reset it); that limiter is approximate
  and per location.
- **Bearer**: a registration lets its holder push to one phone, as one pair, until it expires or the sealing key
  rotates. A paired host and the phone hold it; a copy outlives the host's removal until expiry. Faster revocation
  needs relay state, declined (Revocation and lifetime below).
- **Registration from a token**: `/register` turns a raw APNs token into a send grant only for an attested app, and
  Apple delivers only to devices with agterm installed, since the topic is ours. App Attest does not limit request
  volume: a flood still costs the daily quota.
- **What leaves the network**: the relay and Apple see the device token, host and session names, routing ids and when
  events happen. No question text, answers or terminal content.
- **Logging**: outcomes and status codes only; no bodies, tokens or registrations. No token in a public request URL;
  the upstream APNs path carries it, as Apple requires, and is never logged.

## Revocation and lifetime (decided 2026-12-04)
- Stateless registrations, no relay storage: a removed phone stops its host's sends at once, and a copied registration
  works until it expires. Workers KV and a Durable Object were declined.
- A registration lives 30 days; the phone renews it on each connect to that host, so pushes lapse only after a month
  without opening the app for that host.

## Technical Details
- APNs: team `H7K73622CK`, topic `com.umputun.agterm.iphone`, production endpoint, token auth with a production-scoped
  `.p8` held as a Worker secret, JWT cached per isolate and renewed inside Apple's window.
- App: `aps-environment = production` in Release, `development` in Debug (simulator pushes only), and the App Attest
  capability, in `ios/project.yml`; the attested key id and the app credential live in the keychain, and a refused or
  invalid key is replaced by a new one.
- Host book: `phone-push.json` in the agterm state directory, keyed by the phone's public key, written by rename.
- `agtermctl phone push` opens no socket, like `phone pair|list|remove` (decided 2026-12-04): it writes the book
  in the state directory the CLI resolves for the socket, so enrollment works while agterm is not running, and
  both hosts read the book before each send. Read-back is a `push` flag on each phone in
  `agtermctl phone list --json`.
- Relay URL is a constant in agtermCore; tests inject the sender.

## What Goes Where
- **Implementation Steps**: code, tests and docs in this repo.
- **Post-Completion**: the Apple push key, the Worker deploy and DNS, and checks on the real phone.

## Implementation Steps

### Task 1: Push relay Worker

**Files:**
- Create: `push-relay/src/index.js`, `push-relay/src/apns.js`, `push-relay/src/seal.js`, `push-relay/src/attest.js`
- Create: `push-relay/test/*.test.js`, `push-relay/cloudflare.config.ts`, `push-relay/README.md`

- [x] transport preflight before any relay code: a throwaway Worker on Eugene's account POSTs to
      `api.push.apple.com/3/device/<bogus>` with a bogus JWT; an APNs JSON `reason` back proves the Worker reaches
      APNs over HTTP/2. Anything else stops the task and the Go fallback goes to Eugene. The throwaway is deleted after.
- [x] `/challenge`, `/attest` and the assertion check in `/register` with the contracts in Solution Overview, the App
      Attest root CA bundled, request size capped before parsing
- [x] the attestation and assertion fixtures also pass in local workerd (`cf dev`), which checks the runtime's
      certificate-chain and DER ECDSA handling apart from Node
- [x] `/register` seals `{token, host id, expiry}` with AES-GCM under the `SEAL_KEY` secret, base64url out; `open`
      requires an expiry for registrations and none for app credentials
- [x] `/push` opens a registration, refuses a forged, expired or malformed one, validates the wire fields named in
      Solution Overview, builds the alert text and payload itself, caps `apns-expiration`
- [x] APNs client: ES256 JWT from the `.p8` secret, cached per isolate, POST to `/3/device/<token>` with `apns-topic`,
      `apns-push-type: alert`, `apns-collapse-id`; per-token send cap through the Workers rate limiting binding
- [x] logging: outcome and status only; terminal APNs answers (`410`, `BadDeviceToken`) returned to the host as one
      distinct status
- [x] tests: attestation refused for a wrong chain, RP ID, `aaguid`, nonce or counter, using Apple's sample
      attestation where one is published and generated fixtures otherwise; keyId not matching the leaf key refused;
      both authenticator layouts; a category other than 2 or 4 refused; assertion refused for a wrong key, challenge,
      payload, RP ID or zero counter; a shared fixture of the whole `/register` body, its `clientData` string field
      included, with that field's hash, the same one the phone tests use; an app credential mints a fresh registration
      after its first registration expired; the same register request at two times in the window gets the same
      expiry; expired challenge refused; seal round trip, tamper and expiry refusal, field validation, alert built from
      names only, JWT shape and reuse, APNs request shape through a stub `fetch`, terminal-answer mapping,
      per-recipient cap
- [x] run `node --test` - must pass before task 2

### Task 2: Host push book, enrollment and push decision (agtermCore)

**Files:**
- Create: `agtermCore/Sources/agtermCore/PhonePush.swift`
- Modify: `HeldQuestions.swift`, `AppStore.swift`, `AppStore+AgentAsk.swift`, `AppStore+Status.swift`,
  `AuthorizedPhones.swift`, `agtermctlKit/PhoneCommands.swift`, `agtermctlKitTests/PhoneCommandsTests.swift`
- Create: `agtermCore/Tests/agtermCoreTests/PhonePushTests.swift`

- [x] enrollment: `phone push --key` files the registration in `phone-push.json` under a managed phone key, refuses an
      unknown key, `--clear` drops the entry
- [x] before each send the book drops entries whose key is no longer a managed phone; a terminal relay answer clears
      the entry only if it still holds the registration that was sent
- [x] push decision: one push per waiting episode per session as defined above; not viewed and no phone presence, as
      separate predicates; origin panes only, primary or split of a live session; sends run off the control path with
      a bounded queue and timeout (the queue bound is `PhonePush.inFlightLimit`; the request timeout belongs to Task
      3's sender)
- [x] `push` flag per phone in `phone list --json`; `phone push` is socket-free like its siblings
- [x] tests: unknown key refused, replace and clear, reconcile after
      an outside removal, stale terminal answer keeps a newer registration, hold then hook `blocked` sends once,
      standalone `blocked` sends once, re-asserted `blocked` and a second split's hold in the same episode send nothing, viewed or phone-open pane sends nothing,
      mirrored status sends nothing, scratch and ended panes send nothing, CLI round trip
- [x] run `swift test` - must pass before task 3

### Task 3: Mac and agterm-server wiring

**Files:**
- Create: `agtermCore/Sources/agtermCore/PhonePushRelay.swift`, `agtermCore/Tests/agtermCoreTests/PhonePushRelayTests.swift`
- Modify: `agterm/Control/ControlServer.swift`, `agterm/Control/ControlServer+HeldQuestions.swift`,
  `AgtermServerKit/AgtermServer.swift`, `AgtermServerKit/ServerActions.swift`, `AgtermServerKit/ServerActions+HeldQuestions.swift`
- Modify: `agtermTests/ControlServerAskTests.swift`, `AgtermServerTests/ServerActionsHeldQuestionsTests.swift`,
  `AgtermServerTests/ServerTestSupport.swift`

- [x] both hosts give `PhonePush` their view check, phone presence and the real sender (URLSession, with
      FoundationNetworking on Linux)
- [x] tests on each host: the question hook's real sequence on a hidden pane pushes once, a viewed pane does not
- [x] run the targeted hosted tests and `swift test` - must pass before task 4

### Task 4: Phone registration and notification handling

**Files:**
- Modify: `ios/project.yml` (entitlement), `ios/App/Hosts/Pairing.swift`, the app entry and connection code
- Create: `ios/App/Hosts/PushRegistration.swift`, `ios/Tests/PushRegistrationTests.swift`

- [x] ask for notification permission right after the first host is added
- [x] App Attest: generate and attest a key once per install, keep the key id and credential in the keychain, sign
      each `/register` with an assertion over the exact `clientData` bytes it sends. One enrollment in flight, shared by all hosts. A timeout, 429 or 5xx is
      retried with the same key; Apple's `serverUnavailable` is retried with the same key and client-data hash; an
      attestation already obtained is re-sent after a lost relay reply while its challenge is valid. Only a refused
      key (`invalidKey`, or the relay rejecting the attestation) is replaced. An unsupported device has no push and
      everything else works.
- [x] a wanted state per host (registration or clear), changed on host add, token change, permission change seen at
      launch or foreground, and nearing expiry; delivered with `phone push` on the next connected link to that host and
      sent serially per host, a confirmation acknowledging only the exact update sent
- [x] tap: connect, wait for a fresh catalog, open the question sheet for an unresolved hold, the session for a blocked
      pane, stay on the list when the target ended or the host was removed
- [x] on each fresh catalog remove delivered alerts whose item no longer applies
- [x] show the notification and the tap result on the simulator (`xcrun simctl push`) to Eugene before writing tests
- [x] tests: the shared `clientData` byte fixture hashes to the relay's expected value; enrollment with a stub relay
      and host, each trigger, a host offline at the change gets it on next connect, a clear recorded while a set is in flight stays pending, tap routing for each target state (a question-less alert on a session that now holds a question included), alert cleanup
- [x] run `make test-ios` - must pass before task 5

### Task 5: Docs, verification and close
- [ ] `site/docs.html` phone section: notifications, what they say, what leaves the network, how to turn them off
- [ ] `site/commands.html` and the bundled skill reference: `phone push`, the `push` read-back flag
- [ ] `.claude/rules/control-api.md`: the push book and episode contract, owned once; `ARCHITECTURE.md`: the relay
- [ ] repo `CLAUDE.md`: agtermCore and the app stay agent-agnostic, features hang off agterm's own events,
      never an agent's name (approved 2026-12-04)
- [ ] run all gates: `swift test`, `make test-app`, `make test-ios`, `make lint`, `node --test` in `push-relay/`
- [ ] move this plan to `docs/plans/completed/`

## Post-Completion
*Items requiring manual intervention or external systems - no checkboxes, informational only*

**External system updates** (each asked before it is done):
- create a production-scoped APNs auth key in the Apple developer portal and enable Push Notifications on
  `com.umputun.agterm.iphone`
- deploy `push-relay/` with `cf deploy`, secrets `APNS_KEY`, `APNS_KEY_ID`, `SEAL_KEY`, route `push.agterm.com`,
  workers.dev off, and a rate limiting rule on the route
- upload a TestFlight build with the push entitlement

**Manual verification, before merge**:
- enrollment gate, before relying on it: a production TestFlight build attests and registers against the deployed
  Free Worker, and the attestation's RP ID, `aaguid` and extensions are logged once as outcomes for the record
- on the real phone with the TestFlight build: pair, allow notifications, lock the phone, trigger a held question and a
  standalone blocked status on the demo Mac and on an agterm-server host, tap each, check it opens the right place and
  the alert clears once answered

Smells pre-check: skipped - non-Go project
