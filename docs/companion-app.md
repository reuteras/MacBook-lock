# Spec: Companion app — lock the Mac and check its status from iPhone and Apple Watch

|            |                                                                                                                       |
| ---------- | --------------------------------------------------------------------------------------------------------------------- |
| Status     | Draft v1 — design only, nothing implemented. Work starts when the Apple Developer Program membership is approved.     |
| Project    | [reuteras/MacBook-lock](https://github.com/reuteras/MacBook-lock)                                                     |
| Components | `CompanionLink` (Swift, shared, next to `ProximityCore` and `PeerLink`), `MacBookLock` (macOS app), `MacBookLock iOS` |
| Date       | 2026-12-18                                                                                                            |

---

## 1. Summary

MacBook Lock runs on the Mac and locks it when the user's iPhone or Apple Watch moves away. The companion app adds the other direction: from the iPhone, the Apple Watch, a widget, Control Center or Siri the user can

1. **see the Mac's status:** locked or unlocked, whether automatic locking is on, whether the device is near, and the last lock and its reason, and
2. **lock the Mac now.**

The Mac and the companion app talk through the user's **private CloudKit database**. There is no server of our own, no port opened on the Mac and no pairing step: every device signed in to the same Apple Account can read the Mac's status and ask it to lock, and nobody else can.

The companion app never unlocks the Mac and cannot stop it from locking.

## 2. Goals

- G1. Lock from anywhere: a lock request reaches a Mac that is awake and online, and the Mac locks, typically within 5 s.
- G2. Status from anywhere: the phone, the watch and the widgets show the Mac's last known state **and how old it is**. They never show stale data as current.
- G3. The user sees whether a lock request worked: the Mac reports the result of its existing "is the screen really locked?" check, and the app shows **Locked** only after that confirmation.
- G4. Lock only. No message can unlock the Mac, pause automatic locking, turn off the emergency override or change settings (§3).
- G5. No infrastructure of our own: CloudKit private database only. No APNs key, no server, no third-party service.
- G6. Only devices on the user's Apple Account can read status or send commands. Status fields are stored as CloudKit encrypted values.
- G7. The companion feature is **off by default** in the Mac app. Until the user turns it on, the Mac makes no CloudKit calls.
- G8. Record formats, command validation and status rules live in the `CompanionLink` target and are tested with `swift test` on macOS and Linux in CI, the same way as `ProximityCore` and `PeerLink`.
- G9. Widgets everywhere it makes sense: Home Screen, Lock Screen, StandBy, Control Center, and the Apple Watch Smart Stack and watch faces (§9).

## 3. Non-goals

- Unlocking the Mac, from any device, in any version.
- Changing settings, pausing or resuming automatic locking from the phone (may come later as a separate spec; it weakens G4).
- Live Activities. Updating them remotely needs an APNs key and a server that sends pushes (conflicts with G5).
- Bluetooth between the phone and the Mac for commands. The Mac already uses Bluetooth to measure distance; a second, direct channel can be added later if CloudKit latency turns out to be a problem (§16).
- Talking to the Windows PC. The PC is reached only through the Mac, as today (§6.3).
- Android, or iCloud accounts other than the one the Mac is signed in to.
- An iPad-specific design. The iPhone app runs on iPad as is.

## 4. Terminology

| Term          | Meaning                                                                                       |
| ------------- | --------------------------------------------------------------------------------------------- |
| Mac           | MacBook Lock app with the companion feature on                                                |
| Companion     | The iPhone app, its Apple Watch app, their widgets, controls and App Intents                  |
| Container     | CloudKit container `iCloud.io.github.reuteras.MacBookLock`, shared by the Mac and companion   |
| Zone          | Custom record zone `MacBookLock` in the user's private database                               |
| `mac_id`      | Random UUID of one MacBook Lock install, created once and kept; the name of its status record |
| Status record | One `MacStatus` record per Mac, written only by that Mac                                      |
| Command       | One `LockCommand` record, written by the companion, read and deleted by the Mac               |
| Heartbeat     | A status write with no state change, so the companion can tell an awake Mac from a silent one |
| Stale         | A status older than the staleness limit (§7.3); shown as "last seen …", never as current      |
| App Group     | `group.io.github.reuteras.MacBookLock`, shared by the iOS app, the watch app and the widgets  |

## 5. Architecture

```text
 ┌────────────── Mac (user session) ──────────────┐                 ┌────────────── iPhone ──────────────────┐
 │ LockController ─► CompanionService ─► CKDatabase├── MacStatus ───►│ App ─► App Group cache ─► Widgets       │
 │       ▲                 ▲                       │   (private DB)  │  ▲         ▲                            │
 │       │ lock            │ CKRecordZone-         │                 │  │ App Intent "Lock Mac" ◄── Control,  │
 │ ScreenLocker ◄─ Lock- ──┤ Subscription push ◄───┤◄─ LockCommand ──┤──┘          Siri, Shortcuts, widgets   │
 │  isLocked check  Command│ + 5 min poll          │                 └────────────────────────────────────────┘
 │ PeerLinkService (PC) ◄──┘                       │                 ┌────────────── Apple Watch ─────────────┐
 └─────────────────────────────────────────────────┘◄─── same ──────►│ App, Smart Stack widget, complication  │
                                                                     └────────────────────────────────────────┘
```

- **One shared transport for everyone.** The watch app talks to CloudKit itself over Wi-Fi or cellular. It does not depend on the iPhone being nearby, and WatchConnectivity is not used for commands.
- **The Mac never listens on a port.** It receives commands through a CloudKit subscription (a silent push delivered by the system) and, as a fallback, by fetching zone changes every 5 minutes while awake.
- **The companion never writes `MacStatus`; the Mac never writes `LockCommand`** except to delete it after handling. Each side owns its record type.

## 6. Locking the Mac

### 6.1 Flow

1. The user taps **Lock** (app, widget, control, complication) or runs the **Lock Mac** App Intent (Siri, Shortcuts, Action button).
2. The companion saves a `LockCommand` record (§8.2) in the zone and shows **Sending…**.
3. CloudKit pushes a zone change to the Mac. The Mac fetches the changes, finds the command and validates it (§8.3).
4. The Mac locks exactly like the menu's **Lock Now** (§6.2), with reason `remote`.
5. After the existing lock check delay, the Mac writes its status with `screen_locked`, `last_lock` and `last_command` filled in, then deletes the command record.
6. The companion sees the status change (push to the app if running, otherwise on next refresh) and shows **Locked** with the time. If the Mac answered `last_command.result = "not_locked"`, it shows **Mac did not lock** instead.
7. If no answer arrives within 30 s, the companion shows **No answer from the Mac** with the time of its last status, and leaves the command to expire (§8.3).

### 6.2 Same rules as Lock Now

A remote lock is an explicit request by the user, so it follows the menu's **Lock Now**, not the automatic lock:

- It is **not** blocked by pause, by automatic locking being off, or by the emergency override (`MacBookLock-disable`). The override exists to stop a buggy app from locking over and over; it must not stop a lock the user asked for. The rate limit in §8.3 keeps a fault in the companion from causing a lock loop.
- It runs the same "is the screen really locked?" check as automatic locks. If the screen did not lock, the Mac puts the display to sleep, posts its notification and sends a Pushover alert (if set up), and reports `not_locked`.

### 6.3 Windows PC

When Peer Lock is on, **Lock Now** also locks the paired PC (peer-lock spec §6). A remote lock does the same: the Mac sends its `lock_now` burst before locking itself. The companion shows the PC's state from the Mac's status (`peer` field) but never talks to the PC.

## 7. Status

### 7.1 What the Mac publishes

The Mac writes its `MacStatus` record (§8.1):

- on every change of a published field (screen locked or unlocked, guarding state, proximity state, new lock, command handled, Peer Lock state),
- on `NSWorkspace.willSleepNotification` with `power = "sleeping"` (best effort; the write may not finish),
- on wake and when the network path becomes satisfied,
- as a **heartbeat** every 15 minutes while awake, even if nothing changed.

Changes are coalesced: at most one write per 5 s, the last state wins. RSSI is published rounded to 5 dBm, and an RSSI change alone does not cause a write (it would write every 2 s). It is sent along with the next write.

### 7.2 What the companion shows

| Mac state (from status)                              | Main line             | Detail line                                         |
| ---------------------------------------------------- | --------------------- | --------------------------------------------------- |
| `screen_locked = true`, fresh                        | **Locked**            | "Locked 14:02 · device moved away" (last lock)      |
| `screen_locked = false`, guarding `on`, fresh        | **Unlocked**          | "Guarding · Watch near (−58 dBm)"                   |
| `screen_locked = false`, guarding `paused`           | **Unlocked · paused** | "Paused until 15:30"                                |
| `screen_locked = false`, guarding `override` / `off` | **Unlocked · off**    | "Automatic locking is off (override)" / "… is off"  |
| `power = sleeping`                                   | **Asleep**            | "Since 13:10"                                       |
| Status older than the staleness limit                | **Last seen 13:10**   | Last known state, greyed out, with "may be offline" |
| No status record yet                                 | **Not set up**        | "Turn on iPhone and Apple Watch in MacBook Lock"    |

The Lock button is always available, including on a stale or sleeping Mac: the command waits in CloudKit until it expires (§8.3). In that case the companion says **Lock request sent; the Mac has not answered** rather than pretending it worked.

### 7.3 Staleness

A status is **fresh** if `updated_at` is less than 2 × heartbeat interval + 2 minutes old (32 minutes with the default). The companion uses the CloudKit server's `modificationDate` of the record, not the Mac's `updated_at`, to judge age, so a wrong Mac clock cannot make old data look fresh. Widgets compute freshness at render time from the stored date (§9.4).

## 8. Records

All records live in zone `MacBookLock` of the private database of container `iCloud.io.github.reuteras.MacBookLock`. Every field except the record's `mac_id` link is stored in `encryptedValues`. Every record has `schema = 1`; readers ignore records with a higher major version than they know and show "Update the app".

### 8.1 `MacStatus` (record name = `mac_id`)

| Field                 | Type    | Meaning                                                                          |
| --------------------- | ------- | -------------------------------------------------------------------------------- |
| `schema`              | Int     | `1`                                                                              |
| `mac_name`            | String  | Computer name, as in Settings › General › About                                  |
| `app_version`         | String  | MacBook Lock version                                                             |
| `updated_at`          | Date    | Mac clock at the time of writing (informational, see §7.3)                       |
| `heartbeat_s`         | Int     | Heartbeat interval in seconds (default 900)                                      |
| `power`               | String  | `awake` or `sleeping`                                                            |
| `screen_locked`       | Bool    | From `CGSessionCopyCurrentDictionary` (`ScreenLocker.isLocked`)                  |
| `guarding`            | String  | `on`, `paused`, `override`, `off` (not enabled or no device chosen), `measuring` |
| `paused_until`        | Date?   | Set when `guarding = paused`                                                     |
| `proximity`           | String  | `searching`, `near`, `far`, `lost` (`ProximityStatus`)                           |
| `rssi`                | Int?    | Smoothed RSSI rounded to 5 dBm, when known                                       |
| `device_name`         | String? | Name of the monitored iPhone or Apple Watch                                      |
| `last_lock_at`        | Date?   | Time of the last lock by MacBook Lock                                            |
| `last_lock_reason`    | String? | `device_far`, `signal_lost`, `lock_now` (menu), `remote`                         |
| `last_lock_verified`  | Bool?   | Result of the lock check; `false` means the screen did not lock                  |
| `last_command_id`     | String? | ID of the last `LockCommand` handled                                             |
| `last_command_result` | String? | `locked`, `not_locked`, `expired`, `rate_limited`, `rejected`                    |
| `peer`                | String? | Peer Lock: `off`, `paired`, `pc_locked`, `pc_did_not_lock`, `not_responding`     |

### 8.2 `LockCommand` (record name = command UUID)

| Field       | Type   | Meaning                                                                          |
| ----------- | ------ | -------------------------------------------------------------------------------- |
| `schema`    | Int    | `1`                                                                              |
| `mac_id`    | String | Target Mac (not encrypted, so the Mac can tell its own commands from others')    |
| `issued_at` | Date   | Companion clock (informational)                                                  |
| `source`    | String | `iphone`, `watch`, `widget`, `control`, `intent`                                 |
| `from_name` | String | Device name, shown in the Mac's log and notification ("Locked from Apple Watch") |

There is no "unlock" or other action field: the record type itself means "lock". A future command type gets its own record type and its own review.

### 8.3 Validation on the Mac

The Mac handles a `LockCommand` only if **all** of these hold, checked in order. A command that fails is deleted and reported in `last_command_result`:

1. `schema` is a version it knows (else `rejected`).
2. `mac_id` equals its own `mac_id` (else ignored and **not** deleted: it belongs to another Mac).
3. The server `creationDate` is at most **60 s** before the Mac's current time, allowing 30 s of clock skew in the other direction (else `expired`). This is what stops a request queued while the Mac slept from locking it hours later.
4. The command ID has not been handled before (the last 100 IDs are kept; else ignored).
5. No remote lock was carried out in the last 10 s (else `rate_limited`).

Expired commands left by other paths (for example a companion that crashed) are deleted by the Mac when it sees them, and by the companion after 10 minutes.

### 8.4 Subscriptions and fetching

- **Mac:** one `CKRecordZoneSubscription` on the zone with `shouldSendContentAvailable = true`. On a push, or every 5 minutes while awake, it fetches zone changes with a stored change token. The poll costs one small request when nothing changed.
- **iPhone and watch app:** the same zone subscription. On a push they fetch changes, update the App Group cache and call `WidgetCenter.shared.reloadAllTimelines()`. Silent pushes are best effort and may be throttled by the system; the widgets' own refresh (§9.4) covers the gaps.
- **Change tokens** are stored per device. If a token expires, the device fetches the whole zone (a few records).

## 9. Widgets and controls

All widgets read the App Group cache first and render immediately, then refresh from CloudKit in their timeline provider when the cache is older than 5 minutes. Every widget shows the age of the status ("2 min ago", or "Last seen 13:10" when stale).

### 9.1 iPhone and iPad

| Widget                                               | Content                                                                       | Interaction                  |
| ---------------------------------------------------- | ----------------------------------------------------------------------------- | ---------------------------- |
| Home Screen small                                    | Mac name, lock state icon, age                                                | **Lock** button (App Intent) |
| Home Screen medium                                   | Lock state, guarding, device near or far with RSSI, last lock time and reason | **Lock** button              |
| Lock Screen circular                                 | Lock state icon (padlock closed or open, slash for stale)                     | Tap opens the app            |
| Lock Screen rectangular                              | "MacBook · Locked · 14:02" or "Unlocked · Watch near"                         | Tap opens the app            |
| Lock Screen inline                                   | "Mac locked 14:02"                                                            | Tap opens the app            |
| StandBy                                              | The small widget, full-screen layout                                          | **Lock** button              |
| Control (Control Center, Lock Screen, Action button) | "Lock Mac" with the Mac's state as the control's value                        | Runs **Lock Mac**            |

Lock buttons in Home Screen widgets and StandBy are interactive (`Button(intent:)`, iOS 17 or later). They show a progress state while the intent runs and the result from the next status.

### 9.2 Apple Watch

| Widget                                   | Content                              | Interaction             |
| ---------------------------------------- | ------------------------------------ | ----------------------- |
| Smart Stack (rectangular)                | Lock state, guarding, age            | Tap opens the watch app |
| Complications (circular, corner, inline) | Lock state icon / "Mac locked 14:02" | Tap opens the watch app |
| Control (watchOS controls, if available) | "Lock Mac"                           | Runs **Lock Mac**       |

The watch app's main screen has one large **Lock** button and the status from §7.2. Whether controls and interactive widget buttons are available on the watchOS version we target is to be checked when work starts; until then the watch app button is the lock path on the watch.

### 9.3 Configuration

Widgets use `AppIntentConfiguration` with one parameter: **Mac**, chosen from the status records in the zone. Default: the most recently updated Mac. With one Mac, the user never sees the choice.

### 9.4 Refresh budget

WidgetKit limits how often a widget can reload, so a widget may lag the real state by minutes. The design accepts that and makes it visible:

- The timeline provider returns entries every 15 minutes for the next hour, each re-rendering the age text and switching to "Last seen …" once the status passes the staleness limit, without a network call.
- The app reloads timelines when it receives a status change (push, foreground, or after a lock request).
- After a widget's **Lock** button runs, the intent waits up to 10 s for the Mac's confirmation and then reloads the widget, so the widget the user just tapped shows the result.

## 10. App Intents

| Intent             | Parameters | Result                                                                     |
| ------------------ | ---------- | -------------------------------------------------------------------------- |
| **Lock Mac**       | Mac        | Dialog: "MacBook locked", "MacBook did not lock", or "Sent; no answer yet" |
| **Get Mac Status** | Mac        | Returns the status as an entity, so Shortcuts can branch on it             |

Both are `AppShortcut`s ("Lock my Mac with MacBook Lock", "Is my Mac locked"), available to Siri, Spotlight, Shortcuts and the Action button, and on Apple Watch. **Lock Mac** works without opening the app.

## 11. Mac app

### 11.1 `CompanionLink` (platform-independent, Linux-tested)

- `CompanionStatus`, `LockCommandRecord` — `Codable` models of §8 with field-name mapping, independent of CloudKit so they can be tested on Linux.
- `CommandValidator` — §8.3, with the clock, handled-ID set and rate limit injected.
- `StatusFreshness` — §7.3.
- `StatusPresenter` — the table in §7.2 as data (main line, detail line, icon), used by the app, watch app and widgets so they all say the same thing.

CloudKit calls stay in the app targets; `CompanionLink` does not import CloudKit.

### 11.2 `MacBookLock` (app target)

- `CompanionService` — owns the `CKContainer`, creates the zone and subscription on first use, writes status (§7.1), fetches and handles commands (§8.3, §8.4), and exposes its state for the UI (`Off`, `Connected`, `iCloud unavailable`, `Error: …`).
- `LockController` gains `lockRemotely(command:)`, which does what `lockNow()` does with reason `remote` and calls back with the result of the lock check.
- Event sources: `LockController` (status, lock events, guarding changes), `NSWorkspace` (sleep, wake, screen lock and unlock), `NWPathMonitor`, `CKAccountChanged`.
- Setting `companionEnabled`, default **false** (G7). Turning it off removes the subscription and deletes this Mac's status record, so the companion shows "Not set up" instead of stale data.

### 11.3 UI

- **Settings → iPhone and Apple Watch:** enable toggle, iCloud account state, last status write, last command (time, source device, result), **Send test status**.
- **Menu bar menu:** after a remote lock, the log and the notification name the source device ("Locked from Apple Watch").

### 11.4 Signing and entitlements

The Mac app needs the iCloud (CloudKit) capability, the container above and `aps-environment` (for the subscription's silent pushes). A Developer ID app may use CloudKit, but needs a **provisioning profile** embedded in the app bundle. `scripts/build-app.sh` and the release workflow get a step that embeds the profile (stored as a repository secret, like the signing certificate) before signing. Ad-hoc builds from source cannot use CloudKit: the companion section in Settings says so and the feature stays off.

### 11.5 Logging

Reuse `~/Library/Logs/MacBookLock/MacBookLock.log`. Log enabling and disabling, iCloud account changes, subscription setup, every command with its result and source device, and write errors. Never log record contents beyond state names.

## 12. iOS and watchOS apps

| Aspect        | Decision                                                                                                            |
| ------------- | ------------------------------------------------------------------------------------------------------------------- |
| Minimum OS    | iOS 18, watchOS 11 (for controls and current WidgetKit); to be confirmed against the devices in use                 |
| UI            | SwiftUI                                                                                                             |
| Targets       | iOS app, watchOS app, iOS widget extension (widgets + control), watchOS widget extension                            |
| Shared code   | `CompanionLink` from this repository's `Package.swift` (local package reference)                                    |
| Data          | CloudKit private DB (§8); App Group cache of the last status per Mac, written by the apps and the widgets           |
| Background    | Remote notifications (silent push) for status changes; no background location, no Bluetooth                         |
| Notifications | None in v1: Pushover already covers lock alerts. Local notification only for "Mac did not lock" after a remote lock |
| Distribution  | TestFlight, then the App Store                                                                                      |
| Privacy       | No analytics, no third-party SDKs. App Store privacy label: no data collected (data stays in the user's iCloud)     |

## 13. Repository layout and build

```text
Package.swift              + CompanionLink target and tests; platforms gain .iOS(.v18), .watchOS(.v11)
Sources/CompanionLink/     shared models and rules (§11.1)
Tests/CompanionLinkTests/  Linux and macOS tests
Sources/MacBookLock/       + CompanionService.swift, settings section
iOS/                       Xcode project: iPhone app, watch app, widget extensions
  MacBookLock.xcodeproj
  App/  Watch/  Widgets/  WatchWidgets/  Shared/   (App Intents, CloudKit client)
```

- The Mac app keeps building from `Package.swift` with `swift build`, as now. Only the iOS and watchOS apps use an Xcode project, which references the package in the repository root.
- **CI:** the existing build and test jobs add `CompanionLinkTests`. A new macOS job builds the Xcode project for the simulator (`xcodebuild build -scheme … -destination 'generic/platform=iOS Simulator'`), path-filtered to `iOS/**`, `Sources/CompanionLink/**` and `Package.swift`.
- **Releases:** the Mac release workflow stays as is, triggered by `v*` tags. The iOS app gets its own workflow for TestFlight uploads, triggered by `ios-v*` tags, with its own version numbers.

## 14. Security

### 14.1 Invariants

- **I1:** no record, in any version, can unlock the Mac, keep it unlocked, pause automatic locking or remove the emergency override.
- **I2:** only devices signed in to the Mac's Apple Account can read status or send commands (CloudKit private database).
- **I3:** a lock request is carried out at most once, and only within 60 s of its creation (§8.3).

### 14.2 Threats

| Threat                                                  | Mitigation                                                            | Residual                                                       |
| ------------------------------------------------------- | --------------------------------------------------------------------- | -------------------------------------------------------------- |
| Someone else sends lock commands                        | Private database: requires the user's Apple Account                   | Whoever has the account can lock the Mac (annoyance only, I1)  |
| Old command locks the Mac much later                    | Server `creationDate` + 60 s expiry; handled-ID set                   | —                                                              |
| Faulty companion floods commands (lock loop)            | 10 s rate limit; commands deleted after handling                      | At most one lock per 10 s until the user turns the feature off |
| Status reveals presence ("user is away from the Mac")   | Fields in `encryptedValues`; only the account's devices can read them | Apple sees record metadata and timing                          |
| Stale status shown as current ("Locked" when it is not) | Freshness from server `modificationDate` (§7.3); age always shown     | Between heartbeats the state can be up to 15 min old           |
| Command never arrives (offline Mac, throttled push)     | 5 min poll; companion shows "no answer" after 30 s                    | No guarantee; automatic locking on the Mac still applies       |
| iCloud account signed out or changed on the Mac         | `CKAccountChanged` stops the service and shows it in Settings         | —                                                              |

### 14.3 Checklist

- [ ] `CommandValidator` tests cover every rule in §8.3, including clock skew at both edges.
- [ ] Decoding tests with missing, extra and wrongly typed fields, and with a higher `schema`.
- [ ] No code path from a record to anything but `lockRemotely` (review item for every change to `CompanionService`).

## 15. Manual test matrix

| #   | Scenario                                                  | Expected                                                         |
| --- | --------------------------------------------------------- | ---------------------------------------------------------------- |
| 1   | Lock from the iPhone app, Mac unlocked                    | Mac locks; app shows **Locked** within ≈ 10 s                    |
| 2   | Lock from the Home Screen widget                          | Same; the widget updates to **Locked**                           |
| 3   | Lock from the watch app over cellular, iPhone off         | Mac locks; watch shows **Locked**                                |
| 4   | Lock from Control Center and from Siri                    | Mac locks; Siri answers "MacBook locked"                         |
| 5   | Lock request while the Mac is asleep, wake it after 5 min | Mac does **not** lock; status shows `expired`                    |
| 6   | Lock request with the emergency override present          | Mac locks (§6.2)                                                 |
| 7   | Peer Lock on, lock from the phone                         | Mac and PC lock                                                  |
| 8   | Screen lock blocked (simulate the check failing)          | Display sleeps; companion shows **Mac did not lock**             |
| 9   | Mac lid closed for an hour                                | Companion shows **Asleep**, then **Last seen …**                 |
| 10  | Wi-Fi off on the Mac, lock from the phone                 | "No answer from the Mac"; on reconnect within 60 s the Mac locks |
| 11  | Tap Lock five times quickly                               | Mac locks once; later commands `rate_limited`                    |
| 12  | Turn the feature off on the Mac                           | Companion shows **Not set up**                                   |
| 13  | Two Macs on the account, widget configured for the second | Widget shows and locks only the second Mac                       |

## 16. Rollout

1. `CompanionLink` target, models, validator, presenter and tests (can start before the developer account is approved).
2. Mac: provisioning profile in the build, `CompanionService`, settings section (behind the off-by-default toggle).
3. iPhone app and App Intents, TestFlight.
4. iPhone widgets and the control.
5. Watch app and watch widgets.
6. App Store release; readme section.
7. Later, if needed: a Bluetooth fast path for locking when the phone is near the Mac, and a separate spec for pausing from the phone.

## 17. Decisions

1. Same repository or separate? **Same repository**: the Mac and the companion share the record formats and rules in `CompanionLink`, and changes to both land in one pull request.
2. Transport? **CloudKit private database**: works from anywhere, needs no server and no pairing, and access is limited to the user's Apple Account.
3. Does a remote lock respect pause and the emergency override? **No**, it behaves like the menu's Lock Now (§6.2).
4. Live Activities? **No** in v1: they need a push server (§3).
5. Watch through the iPhone or on its own? **On its own** through CloudKit, so it works without the phone nearby.
