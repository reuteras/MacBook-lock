# Spec: Peer Lock — MacBook Lock signals a Windows PC to lock

|            |                                                                                                                                         |
| ---------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| Status     | v2 — `PeerLink` core and Mac app implemented; Windows Lock released ([reuteras/Windows-Lock](https://github.com/reuteras/Windows-Lock)) |
| Project    | [reuteras/MacBook-lock](https://github.com/reuteras/MacBook-lock)                                                                       |
| Components | `PeerLink` (Swift, shared, next to `ProximityCore`), `MacBookLock` (macOS app), Windows Lock (Windows tray app)                         |
| Date       | 2026-12-18                                                                                                                              |

---

## 1. Summary

MacBook Lock decides when the user has walked away, based on the Bluetooth signal from their iPhone or Apple Watch, and locks the Mac. Peer Lock lets the Mac tell **one** paired Windows PC on the same local network that it has done so, and the PC then locks itself.

The Mac is the only sensor. The Windows agent uses only data from MacBook Lock: it has no Bluetooth code, no Identity Resolving Key (IRK) and never talks to the phone or watch. It is a small per-user tray agent that receives authenticated messages and calls `LockWorkStation()`.

v2 changes from the first draft: the PC locks only when MacBook Lock locks the Mac; one Mac and one PC; no mDNS service advertisement; pairing by an authenticated key exchange with a 6-digit comparison code instead of a copied key string.

## 2. Goals

- G1. When MacBook Lock locks the Mac, the paired PC locks within ≤ 3 s (on a working LAN).
- G2. The PC locks **only** when MacBook Lock locks the Mac (§6). Locking the Mac any other way, the Mac sleeping, and lost heartbeats never lock the PC.
- G3. After installation and pairing, the agent locks by default. It needs no configuration.
- G4. The protocol can only cause a lock. No message can unlock or keep a PC unlocked against its local policy.
- G5. Messages are authenticated, encrypted and protected against replay. No unauthenticated network input reaches the lock logic. Pairing resists an active attacker on the LAN (§9).
- G6. Minimal network exposure: UDP only, one port, no service advertisement, the Mac opens no listening socket, and the agent binds its port only when paired or while the user has its pairing window open.
- G7. Protocol logic lives in the `PeerLink` target and is tested with `swift test` on macOS and Linux in CI. Shared test vectors keep the C# agent compatible.
- G8. Peer Lock is **off by default** in the Mac app. Until the user turns it on and pairs a PC, the app opens no sockets and holds no App Nap token (AC4).

## 3. Non-goals

- Unlocking any machine.
- More than one Mac per PC or more than one PC per Mac (v2 is one-to-one).
- Communication over the internet or across routed networks (same LAN only).
- Any Bluetooth or proximity logic on Windows.
- TCP, TLS or any second transport.
- Locking the PC when the Mac is locked by other means (⌃⌘Q, hot corner, screensaver), when it sleeps, or when heartbeats stop.
- Windows → Mac signalling.

## 4. Terminology

| Term             | Meaning                                                                                  |
| ---------------- | ---------------------------------------------------------------------------------------- |
| Mac / sender     | MacBook Lock app with Peer Lock enabled                                                  |
| Agent / receiver | The Windows Lock app, `WindowsLock.exe` (`MacBookLockAgent.exe` up to 0.4.1)             |
| Pairing key      | 256-bit symmetric key shared by the Mac and the agent, derived during pairing            |
| Episode          | A period starting when MacBook Lock locks the Mac and ending when the device is near     |
| Heartbeat        | Periodic STATE message from the Mac                                                      |
| Pairing window   | Up to 2 minutes, opened by the user on the agent, in which it accepts one pairing        |
| Comparison code  | 6-digit code both sides derive during pairing; the user checks they are equal (§9)       |
| `sender_id`      | Random 16-byte ID of one install (Mac or agent), created once and kept across re-pairing |

## 5. Architecture

```text
 ┌──────────────── Mac (user session) ─────────────────┐          ┌──────── Windows (user session) ─────────┐
 │ CoreBluetooth ─► ProximityPolicy ─► LockController ─┤          │                                          │
 │                      (locks the Mac) │              │   UDP    │  UdpClient ─► dispatch by msg_type        │
 │ NSWorkspace sleep/wake/power-off ───►│              │  47820   │     STATE/PAIR_CONFIRM ─► PeerReceiver    │
 │                                      ▼              ├────────► │        ─► LockPolicy ─► LockWorkStation() │
 │ PeerStateMachine ─► PeerFrame ─► NWConnection (UDP) │ AES-GCM  │     PAIR_HELLO/REVEAL (pairing window)    │
 │ Status in menu ◄──────────── ACK ◄──────────────────┼──────────┤  WTS session events ─► ACK              │
 └─────────────────────────────────────────────────────┘          └──────────────────────────────────────────┘
```

- **Direction:** the agent listens; the Mac sends from one connected UDP socket and receives the agent's replies on it. The Mac never listens on a port.
- **Addressing:** no mDNS service advertisement and no browsing. During pairing the user types the PC's name
  or IP address, shown in the agent's pairing window. The Mac stores what was typed and connects to it; for a
  bare computer name it appends `.local`, which Windows 10 and later answer through their built-in mDNS host
  name responder. The Mac also remembers the last address that sent a valid ACK and uses it when the name does
  not resolve.
- **Replies:** the agent replies only to authenticated messages, and during its pairing window to the one pairing exchange it accepted (§9.4).

## 6. When the PC locks

The Mac publishes a STATE with these flags:

| Flag       | Set when                                                                                              | Cleared when                 |
| ---------- | ----------------------------------------------------------------------------------------------------- | ---------------------------- |
| `away`     | MacBook Lock's automatic lock fires (proximity or signal lost), see below                             | The device is near again     |
| `sleeping` | `NSWorkspace.willSleepNotification`                                                                   | `didWakeNotification`        |
| `disabled` | Automatic locking is off: not enabled, no device chosen, paused, emergency override, measuring signal | Automatic locking is back on |

`away` is set exactly when `LockController` decides to lock the Mac and every guard passed (enabled, device
chosen, not paused, no override, not measuring signal), **including** when the Mac's screen happens to be
locked already: the user walked away, so the PC must lock. The Mac sends `away` **before** calling its own
lock routine, so both lock at about the same time. Every automatic lock starts a new episode (`episode` + 1),
even if the device was not seen near in between.

The menu's **Lock Now** locks the Mac through MacBook Lock, so it also locks the PC: the Mac sends one burst with `reason: "lock_now"`.

`sleeping` and `disabled` are informational: the agent shows them but never locks on them. `mac_locked` from draft v1 is removed: other ways of locking the Mac do not lock the PC.

## 7. Behaviour while the Mac is locked or asleep

| Mac condition                                    | Bluetooth scan   | Network    | Peer Lock behaviour                                                                                                                                          |
| ------------------------------------------------ | ---------------- | ---------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Screen locked                                    | Running          | Up         | Full function. Heartbeats continue.                                                                                                                          |
| Display asleep                                   | Running          | Up         | Full function.                                                                                                                                               |
| App Nap risk                                     | Throttled timers | Up         | Prevented: while Peer Lock is enabled and a PC is paired the app holds `ProcessInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason:)`. |
| System sleep (lid closed on battery, idle sleep) | Stopped          | Down       | Mac sends `sleeping` (best effort, one burst) on `willSleep`. The agent shows "Mac asleep" and does **not** lock.                                            |
| Wake                                             | Restarts         | Reconnects | Mac sends a burst on `didWake` and a heartbeat when the network path becomes satisfied.                                                                      |

## 8. Protocol

### 8.1 Transport

- UDP, unicast. Default port **47820** (configurable on both sides).
- One datagram = one message. Maximum datagram size 512 bytes.
- No fragmentation, no sessions at the transport level.

### 8.2 Encrypted frame format (STATE, ACK, PAIR_CONFIRM)

```text
offset  size  field
0       4     magic       = "MBL1" (0x4D 0x42 0x4C 0x31)
4       1     version     = 0x01
5       1     msg_type    (see 8.4)
6       16    sender_id   (bytes)
22      12    nonce       (random per message, CSPRNG)
34      n     ciphertext  (AES-256-GCM over the JSON payload)
34+n    16    tag         (GCM tag)
```

- Algorithm: **AES-256-GCM**. AAD = bytes 0..33 (the whole header including nonce).
- Swift: `CryptoKit.AES.GCM` on macOS, `swift-crypto` (same API) on Linux for the tests. C#: `System.Security.Cryptography.AesGcm`.
- Random 96-bit nonces: with heartbeats every 5 s, a key sees ~6.3 M messages/year, far below the ~2³² safety bound for random GCM nonces. Re-pairing creates a new key.

The pairing messages (§9.3) share bytes 0..21 but are not encrypted.

### 8.3 Payload (plaintext JSON, UTF-8)

STATE (Mac → agent):

```json
{
  "v": 1,
  "session": "b3f1c2d4e5a6f708",
  "seq": 1842,
  "ts": 1765894123456,
  "state": {
    "away": false,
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
| `state`       | object              | Flags from §6; all three are required                                  |
| `reason`      | string              | `heartbeat`, `state_change`, `lock_now`, `sleeping`, `goodbye`, `test` |
| `episode`     | uint32              | Increments every time `away` goes false → true                         |
| `interval_ms` | int                 | Sender's heartbeat interval (2000–30000)                               |
| `peer_name`   | string              | Only in PAIR_CONFIRM, with `reason: "pair_confirm"`: the Mac's name    |
| `pad`         | string              | Optional filler (`0` characters) to reach the minimum size; ignored    |

The Mac sends compact JSON (no insignificant whitespace) and adds `pad` when the plaintext would otherwise be shorter than **320 bytes**, so that it is at least 320 bytes (STATE and PAIR_CONFIRM alike).
This keeps every ACK smaller than the message it answers (§13.3). Receivers must ignore `pad`, and must accept STATE messages up to the frame size limit.

ACK (agent → Mac), sent in reply to every accepted message (rate-limited to 1/s except for `state_change`/`lock_now`/`test`/`pair_confirm`):

```json
{
  "v": 1,
  "ack_session": "b3f1c2d4e5a6f708",
  "ack_seq": 1842,
  "ts": 1765894123470,
  "pc": {
    "locked": true,
    "lock": "locked",
    "lock_req": { "session": "b3f1c2d4e5a6f708", "seq": 1838 },
    "last_lock_reason": "away",
    "agent_version": "1.0.0"
  }
}
```

ACKs use the same frame format and key, with the agent's own `sender_id` and a random nonce, and compact JSON.

| Field                 | Type   | Notes                                                                                                                                                            |
| --------------------- | ------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `pc.locked`           | bool   | The PC's session is locked **now**. A lock that is still pending is not locked.                                                                                  |
| `pc.lock`             | string | Result of the agent's most recent lock (§10.4): `pending`, `locked` or `failed`. Left out before the agent's first lock. A Mac ignores a value it does not know. |
| `pc.lock_req`         | object | `{"session", "seq"}` of the STATE message that triggered that lock. Present exactly when `lock` is.                                                              |
| `pc.last_lock_reason` | string | `away` or `lock_now`; `null` or left out before the agent has locked.                                                                                            |
| `pc.paused_until`     | int64  | ms since the Unix epoch, > 0. Present only while the PC's user has paused locking (§10.1); a value at or before the Mac's clock means not paused.                |
| `pc.agent_version`    | string | At most 16 characters, so the largest ACK stays within the budget (§13.3).                                                                                       |

Receivers accept the fields in any order. Agents older than `lock` (Windows agent 0.3.0 and earlier) report `locked: true` while a lock is pending; for their ACKs the Mac keeps the earlier rule (§11.3).

### 8.4 Message types

| `msg_type` | Name         | Direction   | Encrypted | Accepted                                   |
| ---------- | ------------ | ----------- | --------- | ------------------------------------------ |
| 0x01       | STATE        | Mac → agent | yes       | when paired                                |
| 0x02       | ACK          | agent → Mac | yes       | by the Mac only                            |
| 0x03       | PAIR_CONFIRM | Mac → agent | yes       | during pairing, after the exchange (§9.4)  |
| 0x10       | PAIR_HELLO   | Mac → agent | no        | only while the agent's pairing window open |
| 0x11       | PAIR_KEY     | agent → Mac | no        | by the Mac only, during its pairing        |
| 0x12       | PAIR_REVEAL  | Mac → agent | no        | only while the agent's pairing window open |

Unknown types, and known types outside the state that accepts them, are dropped silently and counted.

### 8.5 Timing

| Parameter          | Default                                                                                                   | Range   |
| ------------------ | --------------------------------------------------------------------------------------------------------- | ------- |
| Heartbeat interval | 5 s                                                                                                       | 2–30 s  |
| State-change burst | 3 copies at 0, 250, 750 ms, each with its own `seq` (so the replay guard never counts a copy as a replay) | fixed   |
| "Not responding"   | No ACK (Mac) or no valid message (agent) for max(3 × interval, 10 s). Display only.                       | fixed   |
| Clock-skew window  | ±30 s                                                                                                     | 5–300 s |
| Pairing window     | 120 s for the whole exchange, including the time the user compares codes; one exchange                    | fixed   |
| Pairing retransmit | Mac resends its current pairing message every 1 s until it gets the reply                                 | fixed   |

### 8.6 Receiver validation order (STATE, PAIR_CONFIRM)

The agent processes an encrypted datagram in this order and stops at the first failure. No failure produces a reply.

1. Size within bounds; magic and version match.
2. `sender_id` matches the Mac → select the key **by `msg_type`**, never by trying several: STATE opens only with the stored pairing key, PAIR_CONFIRM only with the pending key of the pairing in progress (outside a pairing it is an unknown type). The Mac's `sender_id` is the same across re-pairing, so this is what keeps the two apart.
3. AES-GCM open succeeds (tag valid, AAD = header).
4. JSON parses, schema valid, `v` supported. `session` is 16 lowercase hex digits, `seq` ≥ 1, `interval_ms` in range. A PAIR_CONFIRM frame must carry `reason: "pair_confirm"` and a `peer_name`; a STATE frame must not. An agent treats an ACK-type frame as an unknown type.
5. `|now − ts| ≤ skew window`.
6. Replay guard (§8.7) accepts `(session, seq)`.
7. Hand state to lock policy (§10).

Each failure class has its own counter, visible in the agent's status window and log (rate-limited).

### 8.7 Replay guard

- The agent keeps `current_session`, `last_seq`, `session_first_ts`.
- Same session: accept only `seq > last_seq`.
- New session ID: accept only if `ts` is within the skew window **and** `ts ≥ session_first_ts` of the current session. This stops an old session from being replayed to roll back state.
- The agent persists the guard per paired Mac and restores it on restart; with no stored state the first fresh message (by `ts`) establishes the session. A configuration reload that keeps the key keeps the guard.
- Pairing: PAIR_CONFIRM goes through a fresh guard for the pending peer. When the pairing completes, that guard becomes the new peer's guard (the next STATE needs a higher `seq` in the same session, or a newer session).
- Residual risk: a message the attacker captures _and suppresses_ can be delivered late, within the skew window. That can delay a lock by at most the skew window, and only while the attacker blocks the newer messages.

The Mac applies the same rule to ACKs, keyed on the agent's `sender_id`, except that ACKs carry no session: it accepts an ACK only if it opens under the key, its `ts` is within the skew window and `(ack_session, ack_seq)` names a message it sent.

## 9. Pairing

### 9.1 Why a key exchange with a comparison code

Draft v1 moved a random key from the Mac to the PC as a 104-character string. That is only as safe as the channel the user copies it through, and the length invites email, chat or a photo. A password-authenticated key exchange (SPAKE2, CPace) would allow a short code, but .NET has no implementation, so the agent would need hand-written elliptic-curve code.

v2 uses an ephemeral ECDH key exchange authenticated by the user comparing a 6-digit code on both screens. This is the construction of Bluetooth Secure Simple Pairing (numeric comparison) and ZRTP. It needs only primitives built into both platforms, so neither side adds a dependency:

| Primitive                    | Mac (CryptoKit)                | Windows (.NET 10)                                     |
| ---------------------------- | ------------------------------ | ----------------------------------------------------- |
| ECDH P-256                   | `P256.KeyAgreement`            | `ECDiffieHellman` with `ECCurve.NamedCurves.nistP256` |
| Shared secret (x-coordinate) | `sharedSecretFromKeyAgreement` | `DeriveRawSecretAgreement`                            |
| SHA-256, HKDF-SHA256         | `SHA256`, `HKDF<SHA256>`       | `SHA256`, `HKDF`                                      |

### 9.2 Flow

1. **PC:** tray menu → **Pair with Mac…**. The agent opens the pairing window: it binds the UDP port (if not already bound), shows the computer name, its IPv4 addresses and the port, and waits up to 120 s.
2. **Mac:** Settings → **Windows PC** → **Pair…**, the user types the name or address shown on the PC, and the Mac starts the exchange (§9.3).
3. Both sides show the same 6-digit comparison code, as `123 456`. The user checks that the two codes are equal and clicks **Codes match** on both. If they differ, the user clicks **Codes differ** on either side, which aborts the pairing; both sides warn that someone may be interfering.
4. After the user confirms on the Mac, the Mac sends PAIR_CONFIRM under the new key, once per second until an ACK arrives or the window ends. The agent ignores PAIR_CONFIRM until its own user has confirmed, then accepts it (§8.6), stores the Mac, replies with an ACK and shows "Paired with <peer_name>". The Mac stores the PC when the ACK opens under the new key from the agent's `sender_id`.
5. The agent then uses the new key for STATE. Until the original 120 s deadline it keeps the pairing receiver too, in case
   its ACK was lost: it opens only PAIR_CONFIRM, with the new key and the replay guard it shares with the STATE receiver
   (so every resend needs a fresh `seq`), ACKs each one and changes nothing else. After the deadline PAIR_CONFIRM is an
   unknown type again, and the pairing types are no longer accepted.

A pairing replaces the previous peer on each side only when it completes. An aborted or timed-out pairing leaves the old pairing untouched.

### 9.3 Exchange messages

All three are cleartext, with the same first 22 bytes as an encrypted frame:

```text
offset  size  field
0       4     magic       "MBL1"
4       1     version     0x01
5       1     msg_type    0x10, 0x11 or 0x12
6       16    sender_id   of the side sending it
22      16    pairing_id  random per attempt, chosen by the Mac, echoed in every message
38      ...   body
```

| Message     | Body after `pairing_id`                                              | Total size |
| ----------- | -------------------------------------------------------------------- | ---------- |
| PAIR_HELLO  | `commitment` (32) = SHA-256("MBL1 pair commit" ‖ `pk_mac` ‖ `n_mac`) | 70 bytes   |
| PAIR_KEY    | `pk_agent` (65) ‖ `n_agent` (16)                                     | 119 bytes  |
| PAIR_REVEAL | `pk_mac` (65) ‖ `n_mac` (16)                                         | 119 bytes  |

- `pk_*` are ephemeral P-256 public keys in uncompressed X9.63 form (`0x04 ‖ X ‖ Y`, 65 bytes). They are
  created for one attempt and discarded afterwards. A receiver must reject a key that is not a valid point on
  the curve: first byte not `0x04`, a coordinate ≥ p, or y² ≠ x³ − 3x + b (mod p). CryptoKit's
  `x963Representation` initializer checks this; the agent checks it explicitly before `ImportParameters`. The
  invalid-point vectors cover each case.
- `n_*` are 16 random bytes from the CSPRNG.
- String constants are ASCII without a terminator. `‖` is concatenation.
- The exact size is part of the format: any other length is rejected.

Order and retransmission:

1. Mac → PAIR_HELLO. Resent every 1 s (same bytes) until a PAIR_KEY with the same `pairing_id` arrives.
2. Agent: accepts the **first** PAIR_HELLO of the window and binds the attempt to that `pairing_id`, Mac `sender_id` and source address. It replies with PAIR_KEY. A repeat of the identical PAIR_HELLO gets the identical PAIR_KEY again. Any other PAIR_HELLO (different bytes or source) **aborts** the attempt and shows "Another device tried to pair at the same time. Try again."
3. Mac → PAIR_REVEAL. Resent every 1 s (same bytes) until the user has confirmed and PAIR_CONFIRM is acknowledged, or the attempt ends.
4. Agent: checks that SHA-256("MBL1 pair commit" ‖ `pk_mac` ‖ `n_mac`) equals the commitment. On a mismatch it aborts. Repeats of the identical PAIR_REVEAL are ignored; a different one aborts.

### 9.4 Derivation

```text
transcript = SHA-256(PAIR_HELLO ‖ PAIR_KEY ‖ PAIR_REVEAL)        (the three datagrams, bytes as sent)
z          = ECDH(sk_self, pk_other)                            (32-byte x-coordinate)
key        = HKDF-SHA256(ikm = z, salt = transcript, info = "MBL1 pairing key",  L = 32)
code_bytes = HKDF-SHA256(ikm = z, salt = transcript, info = "MBL1 pairing code", L = 8)
code       = big-endian uint64(code_bytes) mod 1 000 000, as 6 digits with leading zeros
```

The Mac can compute everything once it has PAIR_KEY; the agent once it has a valid PAIR_REVEAL. Both show the code only then.

### 9.5 Why this is secure

- **Passive attacker:** sees only ephemeral public keys and nonces. The key depends on the ECDH secret.
- **Active attacker (man in the middle):** must run one exchange with the Mac and another with the agent. The
  Mac commits to `pk_mac` and `n_mac` before it sees any key from the "agent", and reveals them only after;
  the agent sends `pk_agent` and `n_agent` only after it has the "Mac's" commitment. So the attacker has to
  fix its own values on both sides before it learns the honest side's values, and the two codes are
  independent uniform 6-digit numbers. Its chance of making them equal is 1 in 1 000 000 per attempt, and
  every attempt needs the user to open the pairing window and compare codes. A wrong guess shows two different
  codes, and the user aborts.
- **Identity binding:** both `sender_id`s and the `pairing_id` are in the transcript, so the key is bound to these two installs.
- **Key confirmation:** PAIR_CONFIRM and its ACK prove both sides derived the same key before either stores it.
- **Unauthenticated input:** before pairing completes, the agent parses only fixed-size pairing messages, and only during a window the local user opened. Outside it the pairing types are dropped like unknown types.
- **Users who click without looking:** the residual risk. The comparison screen states what the user must check, the code is large, and the agent's window cannot be opened remotely.

### 9.6 Unpairing

- Removing the peer on either side deletes its key. The other side shows **Not responding** until removed there too.
- **Pair again** runs the whole exchange and creates a new key; the old one is deleted when the new pairing completes.

### 9.7 Key storage

| Side    | Storage                                                                                                                                                                                           |
| ------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Mac     | Login keychain, `kSecClassGenericPassword`, service `io.github.reuteras.MacBookLock.peer`, account = agent `sender_id`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (not synced to iCloud) |
| Windows | DPAPI `ProtectedData.Protect(..., DataProtectionScope.CurrentUser)`, stored under `%LOCALAPPDATA%\WindowsLock\peer.json` (`MacBookLockAgent` up to 0.4.1)                                         |

## 10. Agent lock policy

### 10.1 Settings

There is no lock option: the agent always locks on a new `away` episode and on `lock_now`, from the moment pairing completes (G3). The only settings are the port, start at logon, and the clock-skew window.

The tray menu can **pause** locking for 15 min, 1 h or 4 h, and **Resume** ends the pause early. The pause is kept in memory only (an agent restart or reboot ends it).
While paused, the agent skips the lock for a new `away` episode, but the policy still consumes the episode, so the PC does not lock when the pause ends. `lock_now` still locks: it is a deliberate action.
Every ACK during the pause carries `paused_until` (§8.3). Pausing MacBook Lock on the Mac already sets `disabled`, so it pauses the PC as well.

### 10.2 Trigger evaluation

On each accepted STATE message:

```text
if reason == lock_now:                         lock("lock_now"); mark episode consumed if away
elif reason in (test, pair_confirm):           ignore
elif first accepted message since agent start: record baseline; mark episode consumed if away
elif away && !disabled && (session, episode) not consumed:
                                               lock("away"); mark (session, episode) consumed
```

The caller skips `LockWorkStation()` when the PC is already locked, and for `away` while the PC is paused (§10.1); the trigger is consumed either way.
A lock skipped because the PC is already locked is reported as `lock: "locked"` for its request (§10.4); one skipped because of the pause gets no result, and the ACK's `paused_until` explains it.

### 10.3 Re-lock guard

- An `away` episode locks the PC **once**. If the user unlocks the PC while the Mac still reports `away`, the agent does not lock again until it sees a new episode number.
- The consumed episode is keyed by `(session, episode)`, so a restarted Mac app starting again at episode 1 is a new episode.
- **Baseline:** the first accepted message after the agent starts, or after a pairing completes (the policy is reset then), only records state. An `away` episode already in progress does not lock (scenario 9). This avoids a lock at logon.
- `sleeping`, `disabled`, `goodbye` and silence never lock.

### 10.4 Locking and verification

1. Call `LockWorkStation()` (user32). This must happen in the interactive session, which is why the agent is a per-user process, **not** a Windows service (services run in session 0).
   From now on every ACK carries `lock: "pending"` and `lock_req` naming the STATE message (`session`, `seq`) that triggered this lock.
2. Wait up to 3 s for `WTS_SESSION_LOCK` (via `WTSRegisterSessionNotification` / `WM_WTSSESSION_CHANGE`). On the event, ACKs carry `lock: "locked"`.
3. If no lock event: turn the display off with `SendMessage(HWND_BROADCAST, WM_SYSCOMMAND, SC_MONITORPOWER, 2)`, show a toast, write an error log entry, and report `lock: "failed"` (with `locked: false`) in the next ACK. The Mac then shows a warning.
   If the lock event still arrives within 60 s after that, the result changes to `lock: "locked"`, with the same `lock_req`.
   The result stays in the ACKs, with the same `lock_req`, until the next lock replaces it. ACKs are only sent in reply, so the result reaches the Mac with the reply to the next message, normally the next heartbeat.
4. `LockWorkStation` can be blocked by policy (for example `DisableLockWorkstation`). The agent checks this on startup and shows a warning in its status window if locking is disabled.

## 11. Mac app

### 11.1 `PeerLink` (platform-independent, Linux-tested)

- `PeerFrame` — encrypted frames (§8.2), AES-GCM.
- `PeerPayload` — `Codable` STATE and ACK payloads.
- `ReplayGuard` — §8.7.
- `PeerStateMachine` — flags, episode counter and payload sequence (§6).
- `LockRequestTracker` — the per-request lock outcome (§11.3).
- `PeerReceiver` — the §8.6 pipeline with per-class counters (reference for the agent).
- `LockPolicy` — §10 (reference for the agent).
- `PairingHandshake` — §9: message encoding and parsing, commitment, transcript, key and code derivation, for both roles.

`apple/swift-crypto` is pinned exactly (5.2.0; transitive `swift-asn1` 1.7.6 in `Package.resolved`) and linked on Linux only. On Apple platforms the code imports CryptoKit, so the shipped app does not contain swift-crypto.

### 11.2 `MacBookLock` (app target)

- `PeerLinkService` — owns one `NWConnection` (UDP) to the paired PC, sends heartbeats and bursts, receives ACKs, tracks status (`Connected`, `Not responding`, `PC paused`, `The PC did not lock`, `The PC did not confirm the lock`), holds the App Nap token, and runs the pairing exchange.
- Event sources: `LockController` (automatic lock decision, Lock Now, guarding on/off), `NSWorkspace` (`willSleep`, `didWake`, `willPowerOff`), `NWPathMonitor` (heartbeat when the path becomes satisfied).
- Setting `peerLockEnabled`, default **false** (G8). Turning it off sends `goodbye`, closes the connection and releases the activity token.

### 11.3 UI

- **Settings → Windows PC:** enable toggle, paired PC (name, address, last ACK, PC lock state), **Pair…**, **Remove**, **Send test** (sends `reason: "test"`; the agent shows a toast and does not lock).
- **Pairing sheet:** address field, then the comparison code with **Codes match** / **Codes differ**, then the result.
- **Menu bar menu:** a "Windows PC: …" status line.
- **Lock outcome.** Each lock request (the `state_change` burst for an automatic lock, or the `lock_now` burst) is tracked on its own:
  - _pending_ until a result arrives. An ACK's result belongs to the request when its `lock_req` names the request's session and a `seq` at or after the first copy of the burst (the agent may act on any copy).
  - _confirmed_ on `lock: "locked"`; _failed_ on `lock: "failed"` (notification and "The PC did not lock"). A later `lock: "locked"` for the same request (§10.4) changes _failed_ to _confirmed_; nothing else changes a failure.
  - _paused_ when an ACK for the request or a later message carries a future `paused_until` and the request was automatic: the PC skips those (§10.1), so no result will come. Lock Now is not excused by a pause.
  - _unconfirmed_ when no result arrives within max(10 s, 3 s + heartbeat interval + 2 s) (notification and "The PC did not confirm the lock"). A late result still replaces it.
  - Failed and unconfirmed stay in the status for 5 minutes, or until an ACK reports `locked: true`.
  - ACKs without `lock` (agents 0.3.0 and earlier): an ACK for the request or a later message, 3.5–20 s after it, gives _confirmed_ if `locked` is true and _failed_ otherwise.

### 11.4 Logging

Reuse `~/Library/Logs/MacBookLock/MacBookLock.log`. Log pairing results, state changes, peer status transitions and every lock outcome except _pending_. Never log keys, codes or frames.

## 12. Windows agent (Windows Lock)

| Aspect     | Decision                                                                                                                                                                                           |
| ---------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Runtime    | .NET 10 (LTS), self-contained single-file, x64 + arm64                                                                                                                                             |
| UI         | `NotifyIcon` tray app (WinForms), status window, pairing window, toasts                                                                                                                            |
| Start      | Per-user at logon via `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` (on by default, option in tray menu)                                                                                    |
| Privileges | Standard user. No admin needed except for the one-time firewall rule.                                                                                                                              |
| Listener   | `UdpClient` bound to the configured port, only while paired or while the pairing window is open                                                                                                    |
| Discovery  | None. No mDNS registration; the pairing window shows the computer name and IPv4 addresses                                                                                                          |
| Firewall   | One-time elevated prompt from the tray adds an inbound UDP rule: Private profile only, port 47820, program-scoped                                                                                  |
| Config     | `%LOCALAPPDATA%\WindowsLock\config.json` (`MacBookLockAgent` up to 0.4.1; port, skew window), `peer.json` (DPAPI-protected key, Mac `sender_id`, Mac name), `replay.json` (the replay guard, §8.7) |
| Logging    | `%LOCALAPPDATA%\WindowsLock\agent.log`, capped at 1 MB with one rollover                                                                                                                           |
| Updates    | Same model as the Mac app: optional GitHub release check, SHA-256 check before install                                                                                                             |
| Multi-user | Each logged-on user runs their own agent. Fast user switching: only the active session's agent binds the port (others retry when their session becomes active)                                     |

## 13. Security

### 13.1 Invariants

- **I1:** no input can unlock a machine or prevent a local lock (Windows idle lock, Win+L, Dynamic Lock remain unaffected).
- **I2:** without the pairing key, an attacker cannot cause a lock or learn the user's presence state.
- **I3:** an attacker on the LAN during pairing completes a pairing with probability ≤ 10⁻⁶ per attempt the user makes, provided the user compares the codes.

### 13.2 Threats

| Threat                                                         | Mitigation                                                                                        | Residual                                                               |
| -------------------------------------------------------------- | ------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------- |
| LAN attacker sends forged STATE to lock the PC (annoyance/DoS) | AES-GCM authentication                                                                            | None without key                                                       |
| Replay of captured messages                                    | `(session, seq)` guard + timestamp window (§8.7)                                                  | Bounded delay of ≤ skew window if attacker also blocks traffic         |
| Attacker blocks traffic so the PC never locks                  | Mac shows **Not responding**; the PC's own idle lock still applies                                | No fail-closed lock (G2)                                               |
| Man in the middle during pairing                               | Commitment + 6-digit comparison (§9.5)                                                            | 10⁻⁶ per attempt; users who confirm without comparing                  |
| Attacker disrupts pairing (competing PAIR_HELLO)               | Attempt aborts with a warning; the user retries                                                   | Denial of pairing only                                                 |
| Presence leak to LAN observers                                 | Payload encrypted; header shows only that a pair exists and the timing of heartbeats              | Traffic analysis: bursts reveal state changes                          |
| Malformed packets against the parser                           | Size limit, fixed-size pairing messages, decrypt before parsing JSON, strict schema, fuzz tests   | —                                                                      |
| Key theft from disk                                            | Keychain (this device only) / DPAPI CurrentUser                                                   | An attacker with the user's session can read it; they have the session |
| Name resolution spoofed so the Mac sends to the wrong host     | Identity is the key: a fake agent cannot produce a valid ACK, so the Mac shows **Not responding** | The fake host receives encrypted heartbeats it cannot read             |
| Clock skew causes false rejects                                | NTP assumed; skew window configurable; agent shows a "clock skew" counter                         | —                                                                      |

### 13.3 Hardening checklist

- [ ] Decoders fuzzed (`swift test` random-input tests + an equivalent on the agent), including the pairing parser.
- [ ] No reflection or amplification: replies only to authenticated messages or the accepted pairing exchange, rate-limited, never larger than the request except PAIR_KEY (119 bytes for a 70-byte PAIR_HELLO, at most once per second, only in the window).
      Budget for ACKs: the largest possible ACK plaintext (every field present and at its longest: 20-digit sequence numbers, 13-digit times, `lock: "pending"`, a 16-character `agent_version`) is 292 bytes, and the Mac pads every STATE and PAIR_CONFIRM to at least 320 (§8.3). Frames add the same 50 bytes to both.
- [ ] Constant-time tag comparison (provided by CryptoKit / `AesGcm`). Commitment compared with `CryptographicOperations.FixedTimeEquals` on the agent.
- [ ] Ephemeral private keys and `z` discarded after the attempt; keys zeroed where the runtime allows.
- [ ] The agent binds its port only while paired or while the pairing window is open.

## 14. Interoperability testing

- `Tests/PeerLinkVectors/vectors.json`:
  - `frames`: fixed key, nonce, header and payload → expected frame bytes, plus must-reject frames (bad tag, bad magic, stale ts, replayed seq, truncated).
    Delivered in file order, each to the receiver its `receiver` field names (`state`: paired; `pair_confirm`: pairing in progress); `expect` is `accept` or the §8.6 failure class (`size`, `magic`, `version`, `unknown_type`, `unknown_sender`, `auth`, `schema`, `clock_skew`, `replay`).
  - `handshake`: fixed ephemeral private keys, nonces and IDs → expected PAIR_HELLO, PAIR_KEY, PAIR_REVEAL bytes, transcript hash, shared secret, key and code.
  - `handshake_rejects`: message sequences one side must refuse, with the rejection: wrong size, bad magic or version, wrong type, wrong `pairing_id` or sender, invalid points (off the curve, coordinate ≥ p, wrong prefix, all zeros), bad commitment, and conflicting repeats.
  - `budget` (§13.3): `smallest_state`, the smallest STATE plaintext the Mac sends (padded to `min_state_plaintext_bytes`), and `largest_ack`, the largest ACK plaintext allowed. Agents check that their own largest ACK is no larger than `min_state_plaintext_bytes`.
  - The frames include a padded STATE (the agent must accept it) and ACKs with `lock` results.
- Generated by `Tests/PeerLinkTests/VectorGenerator.swift` (`PEERLINK_WRITE_VECTORS=1 swift test --filter VectorTests`).
- `PeerLink` tests and the C# agent's tests both consume the same file in CI.

## 15. Manual test matrix

| #   | Scenario                                        | Expected                                               |
| --- | ----------------------------------------------- | ------------------------------------------------------ |
| 1   | Walk away with watch, Mac unlocked              | Mac and PC lock within ≈ delay + 3 s                   |
| 2   | Same, Mac screen already locked by the user     | PC locks                                               |
| 3   | ⌃⌘Q on Mac                                      | PC does **not** lock                                   |
| 4   | Close lid                                       | PC does not lock; agent shows "Mac asleep"             |
| 5   | Unlock PC while watch still away                | PC stays unlocked (episode consumed)                   |
| 6   | Watch returns, then leaves again                | PC locks again (new episode)                           |
| 7   | Emergency override folder created, walk away    | Neither locks                                          |
| 8   | Lock Now from the Mac menu                      | Mac and PC lock                                        |
| 9   | Agent restarted mid-episode                     | No spurious lock                                       |
| 10  | Wi-Fi off on Mac                                | Mac: **Not responding**; PC does not lock              |
| 11  | Pairing, user clicks **Codes differ**           | Both abort; old pairing (if any) still works           |
| 12  | Pairing with a second PAIR_HELLO from elsewhere | Agent aborts with the warning                          |
| 13  | Clock skew 2 min                                | Agent rejects, shows skew counter                      |
| 14  | Group policy disables lock                      | Agent warns at startup; ACK `locked: false`; Mac warns |
| 15  | Fast user switching on PC                       | Only active session's agent responds                   |
| 16  | Lock Now while the PC is paused                 | PC locks; Mac shows no warning                         |
| 17  | Walk away while the PC is paused                | PC stays unlocked; Mac: **PC paused until HH:MM**      |
| 18  | Block the agent's port, then walk away          | Mac: notification and **did not confirm the lock**     |
| 19  | Walk away with the PC already locked            | Mac shows no warning (`lock: locked`)                  |
| 20  | Restart the agent, then replay an old STATE     | Agent rejects it (the replay guard was restored)       |

## 16. Acceptance criteria

- AC1. Scenarios 1–3, 5, 6, 8 pass on a home Wi-Fi network in ≥ 19/20 attempts.
- AC2. All vector tests pass on macOS, Linux and Windows CI.
- AC3. Random-input tests of the frame and pairing decoders find no crash or hang.
- AC4. With Peer Lock disabled, the Mac app opens no UDP sockets and holds no App Nap activity token.
- AC5. No log line contains key material, comparison codes or plaintext payloads beyond the state flags.

## 17. Rollout

1. `PeerLink` target + vectors + tests. **Done.**
2. Mac: pairing exchange, `PeerLinkService`, settings and menu. **Done** (behind the off-by-default toggle).
3. Windows agent MVP: pairing window, listener, lock, ACK, firewall rule, tests against the vectors. **Done** (Windows agent 0.3.0, with the tray pause).
4. Beta: "Peer Lock (experimental)". **Done**; no longer marked experimental since MacBook Lock 0.4.8.
5. Docs: readme section (**done**), firewall notes (**done**: [Windows-Lock › Firewall](https://github.com/reuteras/Windows-Lock#firewall)).

## 18. Decisions (were open questions in draft v1)

1. Lock on any Mac screen lock? **No.** The PC locks only when MacBook Lock locks the Mac (§6).
2. UDP or TCP + mTLS? **UDP only**, for the smallest network exposure.
3. Bluetooth on Windows? **No.** The agent uses only data from MacBook Lock.
4. Pairing? **Ephemeral ECDH with a commitment and a 6-digit comparison code** (§9), not a copied key string and not a hand-written PAKE.
5. Several Macs or PCs? **One Mac and one PC** in v2.
