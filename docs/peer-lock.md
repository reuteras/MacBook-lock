# Spec: Peer Lock — MacBook Lock signals a Windows PC to lock

|            |                                                                                                                             |
| ---------- | --------------------------------------------------------------------------------------------------------------------------- |
| Status     | Draft — rollout step 1 (`PeerLink` core, vectors) implemented                                                               |
| Project    | [reuteras/MacBook-lock](https://github.com/reuteras/MacBook-lock)                                                           |
| Components | `PeerLink` (Swift, shared, new target next to `ProximityCore`), `MacBookLock` (macOS app), new `MacBookLockAgent` (Windows) |
| Date       | 2026-12-16                                                                                                                  |

---

## 1. Summary

MacBook Lock already decides when the user has walked away, based on the Bluetooth signal from their iPhone or Apple Watch. This feature adds a way for the Mac to tell one or more paired Windows PCs on the same local network about that decision, and those PCs then lock themselves.

The Mac is the only sensor. The Windows side needs no Bluetooth logic and no Identity Resolving Key (IRK). It is a small per-user tray agent that receives authenticated state messages and calls `LockWorkStation()`.

It keeps working while the Mac's screen is locked, because a locked screen does not suspend the user session, Bluetooth or networking. It cannot work while the Mac is in **system sleep**. Section 7 covers how that is handled (sleep notification plus heartbeat timeout).

## 2. Goals

- G1. When the Mac decides "away", every paired PC locks within ≤ 3 s (on a working LAN).
- G2. Optionally, lock the PCs whenever the Mac's screen locks for any reason (manual ⌃⌘Q, Mac lock by proximity, hot corner, screensaver).
- G3. Optionally fail closed: lock a PC when heartbeats from its Mac stop (Mac asleep, off the network, app crashed).
- G4. The protocol can only cause a lock. No message can unlock or keep a PC unlocked against its local policy.
- G5. Messages are authenticated, encrypted and protected against replay. No unauthenticated network input reaches the lock logic.
- G6. Protocol logic lives in the `PeerLink` target and is tested with `swift test` on Linux in CI. Shared test vectors keep the C# agent compatible.
- G7. Peer Lock is **off by default** in the Mac app. Until the user turns it on and links a PC, the app opens no sockets, browses no services and holds no App Nap token (AC4).

## 3. Non-goals

- Unlocking any machine.
- Communication over the internet or across routed networks (LAN / same broadcast domain only, v1).
- The Windows PC doing its own Bluetooth proximity detection (separate spec).
- Linux/other agents in v1. The protocol is platform-neutral, so a later agent could use `loginctl lock-session`.
- Windows → Mac signalling (PC locks the Mac). Possible later, since the protocol is symmetric.

## 4. Terminology

| Term             | Meaning                                                                      |
| ---------------- | ---------------------------------------------------------------------------- |
| Mac / sender     | MacBook Lock app with Peer Lock enabled                                      |
| Agent / receiver | `MacBookLockAgent` on Windows                                                |
| Pairing key      | 256-bit symmetric key shared by one Mac and one agent                        |
| Episode          | A period starting when the Mac says `away` and ending when it says `present` |
| Heartbeat        | Periodic state message from the Mac                                          |

## 5. Architecture

```text
 ┌──────────────── Mac (user session) ────────────────┐          ┌──────── Windows (user session) ────────┐
 │ CoreBluetooth ─► ProximityCore.Detector ─► state ──┼─┐        │                                         │
 │ Screen lock notif. ───────────────────────► state ─┤ │  UDP   │  UdpListener ─► PeerLink.Decoder         │
 │ NSWorkspace sleep/wake ───────────────────► state ─┤ ├──────► │        ─► ReplayGuard ─► LockPolicy      │
 │                                                    │ │ AES-GCM│        ─► LockWorkStation()           │
 │ PeerLink.Encoder ◄─ PeerNotifier ◄─────────────────┘ │        │  WTS session events ─► Ack ──────────┐ │
 │ NWBrowser (Bonjour) ◄──── _mbllock._udp ────────────┼────────┤  DnsServiceRegister (mDNS advert)    │ │
 │ Status in menu ◄──────── ACK ◄──────────────────────┼────────┼───────────────────────────────────────┘ │
 └─────────────────────────────────────────────────────┘        └─────────────────────────────────────────┘
```

- **Direction:** the agent listens; the Mac sends. The agent replies with ACKs only to authenticated messages.
- **Discovery:** the agent advertises `_mbllock._udp` over mDNS (Windows `DnsServiceRegister`). The Mac browses with `NWBrowser`. Manual `host:port` entry is supported as a fallback.
- **Why the agent listens:** browsing mDNS from .NET is awkward, while registering is a single Win32 call. The Mac already has first-class Bonjour support.

## 6. Mac-side state model

The Mac publishes one **peer state**, derived from existing detector state plus OS events:

| Peer state     | Source                                                                    | Meaning                                  |
| -------------- | ------------------------------------------------------------------------- | ---------------------------------------- |
| `present`      | Detector: signal above threshold                                          | User near the Mac                        |
| `away`         | Detector: lock condition met (threshold + delay, or out-of-range timeout) | User has left                            |
| `mac_locked`   | `com.apple.screenIsLocked` distributed notification                       | Mac screen locked (any cause)            |
| `mac_unlocked` | `com.apple.screenIsUnlocked`                                              | Mac screen unlocked                      |
| `sleeping`     | `NSWorkspace.willSleepNotification`                                       | Mac about to sleep; heartbeats will stop |
| `disabled`     | Emergency override folder present, or detection paused by user            | Mac is not making proximity decisions    |
| `goodbye`      | App quit / Peer Lock turned off / `willPowerOff`                          | Sender is going away cleanly             |

Notes:

- `away` and `mac_locked` are independent flags; a message carries both (see §8.3) rather than a single enum, so the agent can apply its own policy.
- `com.apple.screenIsLocked` / `screenIsUnlocked` are undocumented but long-standing. If they stop arriving in a future macOS, the menu shows a warning (same pattern as the existing immediate-lock check).
- The Mac sends `away` as soon as the detector _decides_ to lock, **before** calling its own lock routine, so PC and Mac lock at roughly the same time.

## 7. Behaviour while the Mac is locked or asleep

| Mac condition                                    | Bluetooth scan   | Network    | Peer Lock behaviour                                                                                                                       |
| ------------------------------------------------ | ---------------- | ---------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| Screen locked                                    | Running          | Up         | Full function. Heartbeats continue.                                                                                                       |
| Display asleep                                   | Running          | Up         | Full function.                                                                                                                            |
| App Nap risk                                     | Throttled timers | Up         | Prevented: while Peer Lock is enabled the app holds `ProcessInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason:)`. |
| System sleep (lid closed on battery, idle sleep) | Stopped          | Down       | Mac sends `sleeping` (best effort, 3 copies) on `willSleep`. Agent applies `on_sleeping` policy; otherwise heartbeat timeout applies.     |
| Wake                                             | Restarts         | Reconnects | Mac sends a fresh heartbeat immediately on `didWake` and when the network path becomes satisfied.                                         |

## 8. Protocol

### 8.1 Transport

- UDP, unicast to the agent's resolved address. Default port **47820** (configurable on both sides).
- One datagram = one message. Maximum datagram size 512 bytes.
- No fragmentation, no sessions at the transport level.

### 8.2 Frame format

```text
offset  size  field
0       4     magic       = "MBL1" (0x4D 0x42 0x4C 0x31)
4       1     version     = 0x01
5       1     msg_type    (see 8.4)
6       16    sender_id   (random UUID of the sender install, bytes)
22      12    nonce       (random per message, CSPRNG)
34      n     ciphertext  (AES-256-GCM over the JSON payload)
34+n    16    tag         (GCM tag)
```

- Algorithm: **AES-256-GCM**. AAD = bytes 0..33 (the whole header including nonce).
- Swift: `CryptoKit.AES.GCM` on macOS, `swift-crypto` (same API) in `ProximityCore` so it builds and tests on Linux.
- C#: `System.Security.Cryptography.AesGcm`.
- Random 96-bit nonces: with heartbeats every 5 s, a key sees ~6.3 M messages/year, far below the ~2³² safety bound for random GCM nonces. Keys are rotated on re-pairing (§9.4).

### 8.3 Payload (plaintext JSON, UTF-8)

Heartbeat / state message (Mac → agent):

```json
{
  "v": 1,
  "session": "b3f1c2d4e5a6f708",
  "seq": 1842,
  "ts": 1765894123456,
  "state": {
    "away": false,
    "mac_locked": true,
    "sleeping": false,
    "disabled": false
  },
  "reason": "heartbeat",
  "episode": 37,
  "interval_ms": 5000
}
```

| Field         | Type                | Notes                                                                  |
| ------------- | ------------------- | ---------------------------------------------------------------------- |
| `v`           | int                 | Payload schema version                                                 |
| `session`     | hex string (64-bit) | Random per app launch                                                  |
| `seq`         | uint64              | Starts at 1 per session, strictly increasing                           |
| `ts`          | int64               | Sender wall clock, ms since Unix epoch                                 |
| `state`       | object              | Flags from §6                                                          |
| `reason`      | string              | `heartbeat`, `state_change`, `lock_now`, `sleeping`, `goodbye`, `test` |
| `episode`     | uint32              | Increments every time `away` goes false → true                         |
| `interval_ms` | int                 | Sender's heartbeat interval; agent uses it to size the timeout floor   |

ACK (agent → Mac), sent in reply to every valid message (rate-limited to 1/s except for `state_change`/`lock_now`/`test`):

```json
{
  "v": 1,
  "ack_session": "b3f1c2d4e5a6f708",
  "ack_seq": 1842,
  "ts": 1765894123470,
  "pc": {
    "locked": true,
    "last_lock_reason": "mac_locked",
    "agent_version": "1.0.0"
  }
}
```

ACKs use the same frame format and key, with the agent's own `sender_id` and random nonce.

### 8.4 Message types

| `msg_type` | Name         | Direction          |
| ---------- | ------------ | ------------------ |
| 0x01       | STATE        | Mac → agent        |
| 0x02       | ACK          | agent → Mac        |
| 0x03       | PAIR_CONFIRM | Mac → agent (§9.3) |

Unknown types are dropped silently and counted.

### 8.5 Timing

| Parameter                 | Default                                                                                                   | Range                                   |
| ------------------------- | --------------------------------------------------------------------------------------------------------- | --------------------------------------- |
| Heartbeat interval        | 5 s                                                                                                       | 2–30 s                                  |
| State-change burst        | 3 copies at 0, 250, 750 ms, each with its own `seq` (so the replay guard never counts a copy as a replay) | fixed                                   |
| Heartbeat timeout (agent) | 30 s                                                                                                      | max(3 × interval, 10 s) – 600 s, or off |
| Clock-skew window         | ±30 s                                                                                                     | 5–300 s                                 |

### 8.6 Receiver validation order

The agent processes a datagram in this order and stops at the first failure. No failure produces a reply.

1. Size within bounds; magic and version match.
2. `sender_id` matches a paired Mac → select key.
3. AES-GCM open succeeds (tag valid, AAD = header).
4. JSON parses, schema valid, `v` supported. `session` is 16 lowercase hex digits, `seq` ≥ 1, `interval_ms` in range. A PAIR_CONFIRM frame must carry `reason: "pair_confirm"` and a `peer_name`; a STATE frame must not. An agent treats an ACK-type frame as an unknown type.
5. `|now − ts| ≤ skew window`.
6. Replay guard (§8.7) accepts `(session, seq)`.
7. Hand state to lock policy (§10).

Each failure class has its own counter, visible in the agent's status window and log (rate-limited).

### 8.7 Replay guard

- Per paired Mac, the agent keeps `current_session`, `last_seq`, `session_first_ts`.
- Same session: accept only `seq > last_seq`.
- New session ID: accept only if `ts` is within the skew window **and** `ts ≥ session_first_ts` of the current session. This stops an old session from being replayed to roll back state.
- State is in memory only. After an agent restart, the first fresh message (by `ts`) establishes the session.
- Residual risk: within the skew window, an attacker can replay a recently captured message from the _current_ session only if its seq is higher than anything already seen, which cannot happen for a captured (already delivered) message.
  A message the attacker captures _and suppresses_ can be delivered late, within the skew window. That can delay a lock by at most the skew window, and only if the attacker also blocks newer messages, in which case the heartbeat timeout applies.

## 9. Pairing

### 9.1 Overview

Pairing creates a 256-bit random key on the Mac and moves it to the agent out of band, by the user copying it. No PAKE in v1. The key never crosses the network.

### 9.2 Flow

1. Mac: Settings → **Linked computers** → **Add Windows PC**. Mac generates `key` (32 bytes, `SecRandomCopyBytes`) and shows it as:
   - a pairing string: `mbl1:` + Base32(sender_id ‖ key ‖ crc16), grouped in blocks of 4 with `-` for readability.
     50 bytes give exactly 80 Base32 characters (RFC 4648 alphabet, no padding), so the string is 104 characters.
     CRC is CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF), big-endian, over sender_id ‖ key. Parsing ignores case, whitespace and dashes.
     And
   - a QR code of the same string (for a phone-assisted copy).
2. Agent: tray menu → **Pair with Mac…** → paste the string. The agent validates the CRC, stores `sender_id` + key, and starts listening/advertising.
3. Mac browses `_mbllock._udp`. The user picks the PC from the list (instance name = Windows computer name), or enters `host:port` manually.
4. Mac sends `PAIR_CONFIRM` (§9.3). On a valid ACK, the Mac marks the peer as **Linked** and shows it with its last ACK time.

### 9.3 PAIR_CONFIRM

A STATE-format message with `reason: "pair_confirm"` and an extra field `"peer_name"` (Mac's computer name, at most 64 bytes). The agent shows a one-time toast: "Linked to <peer_name>". It proves both sides hold the same key, and binds the agent's `sender_id` on the Mac side from the ACK.

The agent's `sender_id` is not in the pairing string, so until the first ACK the Mac accepts an ACK from any `sender_id` that opens under the pending peer's key, then records that ID.

### 9.4 Unpairing and rotation

- Removing a peer on either side deletes the key. The other side shows the peer as **Not responding** until removed there too.
- **Re-pair** generates a new key; the old one is deleted immediately.
- Optional (v1.1): automatic key rotation every 90 days, using an authenticated `REKEY` message under the old key.

### 9.5 Key storage

| Side    | Storage                                                                                                                                                                                   |
| ------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Mac     | Login keychain, `kSecClassGenericPassword`, service `se.reuteras.MacBookLock.peer`, account = peer `sender_id`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (not synced to iCloud) |
| Windows | DPAPI `ProtectedData.Protect(..., DataProtectionScope.CurrentUser)`, stored under `%LOCALAPPDATA%\MacBookLockAgent\peers.json`                                                            |

## 10. Agent lock policy

### 10.1 Settings

| Setting                                   | Default | Effect                                                                                                  |
| ----------------------------------------- | ------- | ------------------------------------------------------------------------------------------------------- |
| Lock when Mac reports `away`              | On      | Core feature                                                                                            |
| Lock when Mac screen locks (`mac_locked`) | Off     | Lock the PC whenever the Mac locks, for any reason                                                      |
| Lock when Mac goes to sleep (`sleeping`)  | Off     |                                                                                                         |
| Lock on heartbeat timeout (fail-closed)   | Off     | Lock when no valid message for `timeout`                                                                |
| Heartbeat timeout                         | 30 s    |                                                                                                         |
| Respect Mac `disabled`                    | On      | While `disabled` is true, ignore `away` (but still honour `mac_locked`, `sleeping`, timeout if enabled) |

### 10.2 Trigger evaluation

On each accepted message, and on a 1 s internal tick:

```text
trigger =
     (opt.away       && state.away && episode not yet consumed && !(opt.respect_disabled && state.disabled))
  || (opt.mac_locked && state.mac_locked rising edge)
  || (opt.sleeping   && state.sleeping rising edge)
  || (opt.timeout    && now - last_valid_msg > timeout && timeout not yet fired)

if trigger and PC is not already locked:
    lock()
```

### 10.3 Re-lock guard (matches Mac hysteresis)

- An `away` episode locks the PC **once**. If the user unlocks the PC while the Mac still reports `away` (for example the watch is in another room), the agent does not lock again until it has seen `away = false` and then a new episode number.
- `mac_locked` and `sleeping` trigger on **rising edges** only.
- The heartbeat timeout fires once per silence period and is re-armed by the next valid message.
- `lock_now` (reason) always locks, even mid-episode. It is used by the Mac's **Lock linked PCs now** menu item.
- `test` and `pair_confirm` never lock and do not update edge tracking.
- **Baseline:** the first accepted message after the agent starts only records state. An `away` episode, `mac_locked` or `sleeping` already in progress does not lock (scenario 13).
- The consumed episode is keyed by `(session, episode)`, so a restarted Mac app starting again at episode 1 is a new episode.
- The heartbeat timeout is armed by the first accepted message (the agent does not lock at logon while the Mac is off) and disarmed by `goodbye` (a clean shutdown is not a silence).
- The policy returns a lock reason and consumes the trigger; the caller skips `LockWorkStation()` when the PC is already locked.

### 10.4 Locking and verification

1. Call `LockWorkStation()` (user32). This must happen in the interactive session, which is why the agent is a per-user process, **not** a Windows service (services run in session 0).
2. Wait up to 3 s for `WTS_SESSION_LOCK` (via `WTSRegisterSessionNotification` / `WM_WTSSESSION_CHANGE`).
3. If no lock event: turn the display off with `SendMessage(HWND_BROADCAST, WM_SYSCOMMAND, SC_MONITORPOWER, 2)`, show a toast, write an error log entry, and report `pc.locked = false` in the next ACK. The Mac then shows a warning on that peer.
4. `LockWorkStation` can be blocked by policy (for example `DisableLockWorkstation`). The agent checks this on startup and shows a warning in its status window if locking is disabled.

## 11. Mac app changes

### 11.1 ProximityCore (platform-independent, Linux-tested)

New target `PeerLink` (next to `ProximityCore`, which stays dependency-free):

- `PeerFrame` — encode/decode of §8.2, AES-GCM via `swift-crypto`.
- `PeerPayload` — `Codable` structs for STATE and ACK.
- `ReplayGuard` — §8.7, pure logic with an injectable clock.
- `PeerStateMachine` — derives the published flags, episode counter and burst schedule from detector + OS events.
- `PairingCode` — Base32 + CRC16 encode/decode.
- `PeerReceiver` — the §8.6 pipeline with per-class counters (reference for the agent).
- `LockPolicy` — §10.2/10.3 (reference for the agent).

New dependency: `apple/swift-crypto`, pinned exactly (5.2.0; transitive `swift-asn1` 1.7.6 in `Package.resolved`) and linked on Linux only. On Apple platforms the code imports CryptoKit, so the shipped app does not contain swift-crypto. Dependabot (`swift` ecosystem, 7-day cooldown) proposes updates.

### 11.2 MacBookLock (app target)

- `PeerNotifier` — owns one `NWConnection` (UDP) per peer, sends heartbeats/bursts, receives ACKs, tracks per-peer status (`Linked`, `Locked ✓`, `Lock failed ⚠︎`, `Not responding`).
- `PeerBrowser` — `NWBrowser` for `_mbllock._udp`, plus manual endpoint.
- Event sources:
  - `DistributedNotificationCenter`: `com.apple.screenIsLocked`, `com.apple.screenIsUnlocked`
  - `NSWorkspace.shared.notificationCenter`: `willSleepNotification`, `didWakeNotification`, `willPowerOffNotification`
  - `NWPathMonitor`: send a heartbeat immediately when the path becomes satisfied
- Setting `peerLockEnabled`, default **false** (G7). Turning it off sends `goodbye`, closes all connections, stops the browser and releases the activity token.
- App Nap: hold the `beginActivity` token while ≥ 1 peer is linked and Peer Lock is enabled; release it when disabled.
- Emergency override: when the existing `MacBookLock-disable` iCloud folder is present, set `disabled = true` in outgoing state (do not stop sending).

### 11.3 UI

- **Settings → Linked computers:** list of peers (name, address, last ACK, PC lock state), **Add Windows PC…**, **Remove**, **Re-pair**, **Send test** (sends `reason: "test"`; agent shows a toast, does not lock).
- **Menu bar menu:** "Linked PCs: 2 ✓" summary line; **Lock linked PCs now**; a warning line if any peer is `Lock failed` or `Not responding`.
- **Measure tool:** unchanged.

### 11.4 Logging

Reuse `~/Library/Logs/MacBookLock/MacBookLock.log` and the system log, category `peer`. Log state changes, peer status transitions and ACK `pc.locked = false`. Never log keys or full frames.

## 12. Windows agent (`MacBookLockAgent`)

| Aspect     | Decision                                                                                                                                                                 |
| ---------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Runtime    | .NET 8, self-contained single-file, x64 + arm64                                                                                                                          |
| UI         | `NotifyIcon` tray app (WinForms), status window, toasts                                                                                                                  |
| Start      | Per-user at logon via `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` (option in tray menu)                                                                         |
| Privileges | Standard user. No admin needed except for the one-time firewall rule.                                                                                                    |
| Listener   | `UdpClient` bound to the configured port on all interfaces (option: bind to one interface)                                                                               |
| mDNS       | `DnsServiceRegister` (windns.h) with instance = computer name, TXT `v=1`, `id=<agent sender_id>`                                                                         |
| Firewall   | Installer/first run asks once to add an inbound UDP rule: Private profile only, port 47820, program-scoped. Optional remote-address restriction to the Mac's IP.         |
| Config     | `%LOCALAPPDATA%\MacBookLockAgent\config.json` (policy settings), `peers.json` (DPAPI-protected keys)                                                                     |
| Logging    | `%LOCALAPPDATA%\MacBookLockAgent\agent.log`, capped at 1 MB with one rollover; optional Windows Event Log source                                                         |
| Updates    | Same model as the Mac app: optional daily GitHub release check, SHA-256 + Authenticode signature check before install                                                    |
| Multi-user | Each logged-on user runs their own agent instance. Fast user switching: only the active session's agent binds the port (others retry when their session becomes active). |

## 13. Security

### 13.1 Assets and invariants

- **Invariant I1:** no input can unlock a machine or prevent a local lock (Windows idle lock, Win+L, Dynamic Lock remain unaffected).
- **Invariant I2:** without the pairing key, an attacker cannot cause a lock, suppress a lock that policy would otherwise trigger by timeout, or learn the user's presence state.

### 13.2 Threats

| Threat                                                         | Mitigation                                                                                                           | Residual                                                                       |
| -------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| LAN attacker sends forged STATE to lock the PC (annoyance/DoS) | AES-GCM authentication                                                                                               | None without key                                                               |
| Replay of captured messages                                    | `(session, seq)` guard + timestamp window (§8.7)                                                                     | Bounded delay of ≤ skew window if attacker also blocks traffic                 |
| Attacker blocks traffic so PC never locks                      | Fail-closed timeout (opt-in)                                                                                         | If fail-closed is off, PC relies on its own idle lock                          |
| Presence leak to LAN observers                                 | Payload encrypted; header shows only that _a_ MacBook Lock pair exists and the timing of heartbeats                  | Traffic analysis: bursts reveal state changes. Acceptable for v1.              |
| Malformed packets against the parser                           | Size limit, decrypt before parsing JSON, strict schema, fuzz tests on `PeerFrame` decoder                            | —                                                                              |
| Key theft from disk                                            | Keychain (this device only) / DPAPI CurrentUser                                                                      | An attacker with the user's session can read it; they already have the session |
| Spoofed mDNS advertisement redirects the Mac                   | Peer identity is the key, not the name: a fake agent cannot produce a valid ACK, so the Mac shows **Not responding** | Fake agent receives encrypted heartbeats it cannot read                        |
| Clock skew causes false rejects                                | NTP assumed; skew window configurable; agent shows "clock skew" counter                                              | —                                                                              |

### 13.3 Hardening checklist

- [ ] Decoder fuzzed (`swift test` fuzz target + SharpFuzz or equivalent on the agent).
- [ ] No reflection/amplification: ACK only after successful authentication, rate-limited, never larger than the request.
- [ ] Constant-time tag comparison (provided by CryptoKit / `AesGcm`).
- [ ] Keys zeroed from memory after use where the runtime allows.
- [ ] The agent never binds a port until at least one peer is paired.

## 14. Interoperability testing

- `Tests/PeerLinkVectors/vectors.json` in the repository: fixed key, nonce, header and payload → expected frame bytes, plus a set of must-reject frames (bad tag, bad magic, stale ts, replayed seq, truncated).
  Frames are delivered in order to one receiver; `expect` is `accept` or the §8.6 failure class (`size`, `magic`, `version`, `unknown_type`, `unknown_sender`, `auth`, `schema`, `clock_skew`, `replay`).
  Generated by `Tests/PeerLinkTests/VectorGenerator.swift` (`PEERLINK_WRITE_VECTORS=1 swift test --filter VectorTests`); cross-checked once against Python `cryptography`.
- `ProximityCore` tests and the C# agent's tests both consume the same file in CI.
- CI: existing `build.yml` runs Swift tests on macOS + Linux; add a Windows job (`windows-latest`, `dotnet test`) for the agent.

## 15. Manual test matrix

| #   | Scenario                                                    | Expected                                                     |
| --- | ----------------------------------------------------------- | ------------------------------------------------------------ |
| 1   | Walk away with watch, Mac unlocked                          | Mac and PC lock within ≈ delay + 3 s                         |
| 2   | Same, Mac screen already locked                             | PC locks (heartbeats continue while Mac locked)              |
| 3   | ⌃⌘Q on Mac, `mac_locked` option on                          | PC locks within 1 s                                          |
| 4   | Close lid on battery, `sleeping` option off, fail-closed on | PC locks after timeout                                       |
| 5   | Close lid, `sleeping` option on                             | PC locks within 1 s (if `sleeping` frame arrives)            |
| 6   | Unlock PC while watch still away                            | PC stays unlocked (episode consumed)                         |
| 7   | Watch returns, then leaves again                            | PC locks again (new episode)                                 |
| 8   | Emergency override folder created                           | PC ignores `away`; `mac_locked` still honoured if enabled    |
| 9   | Wi-Fi off on Mac                                            | PC: timeout behaviour; Mac: peer "Not responding"            |
| 10  | Wrong key on agent                                          | Mac shows "Not responding"; agent counts auth failures       |
| 11  | Clock skew 2 min                                            | Agent rejects, shows skew counter                            |
| 12  | Group policy disables lock                                  | Agent warns at startup; ACK `locked: false`; Mac warns       |
| 13  | Agent restarted mid-episode                                 | First fresh message re-establishes session; no spurious lock |
| 14  | Two PCs linked                                              | Both lock; per-peer status correct                           |
| 15  | Fast user switching on PC                                   | Only active session's agent responds                         |

## 16. Acceptance criteria

- AC1. Scenarios 1–3, 6, 7 pass on a home Wi-Fi network in ≥ 19/20 attempts.
- AC2. All vector tests pass on macOS, Linux and Windows CI.
- AC3. Fuzzing the frame decoder for 10 min finds no crash or hang.
- AC4. With Peer Lock disabled, the Mac app opens no listening or outbound UDP sockets and holds no App Nap activity token.
- AC5. No log line contains key material or plaintext payloads beyond the state flags.

## 17. Rollout

1. `PeerLink` target + vectors + tests (no UI). **Done.**
2. Windows agent MVP: pairing, listener, lock, ACK.
3. Mac `PeerNotifier`, settings UI, menu items.
4. Beta behind a "Peer Lock (experimental)" toggle.
5. Docs: readme section, threat model summary, firewall notes.

## 18. Open questions

1. Should `mac_locked` be on by default? It is the most intuitive behaviour but changes how people use the PC while the Mac is locked.
2. Is UDP enough, or do we want an optional TCP + mTLS mode for networks that drop UDP between clients (some corporate Wi-Fi with client isolation will block both anyway)?
3. Should the agent also support an IRK-based local Bluetooth check as a second signal (see the Windows-native spec), with "lock if either says away"?
4. PAKE-based pairing (for example a 6-digit code with SPAKE2) instead of copying a 70-character string?
5. One agent paired with several Macs: lock if _any_ says away, or only the most recently active one?
