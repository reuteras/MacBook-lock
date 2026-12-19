# MacBook-lock

[![Build](https://github.com/reuteras/MacBook-lock/actions/workflows/build.yml/badge.svg)](https://github.com/reuteras/MacBook-lock/actions/workflows/build.yml)
[![Latest release](https://img.shields.io/github/v/release/reuteras/MacBook-lock)](https://github.com/reuteras/MacBook-lock/releases/latest)
[![License: MIT](https://img.shields.io/github/license/reuteras/MacBook-lock)](LICENSE)

<img src="Resources/AppIcon/AppIcon-1024.png" alt="MacBook Lock icon" width="128">

A small macOS menu bar app that locks your MacBook when you walk away and forget to lock it.
It follows the Bluetooth signal of your iPhone or Apple Watch: when the signal gets weak
(you walked away) or disappears, the screen locks.

<img src="docs/images/menu-connected.png" alt="The MacBook Lock menu: following an Apple Watch, status Near at -46 dBm, connected" width="294">

## What it does

- Locks the Mac when your iPhone or Apple Watch moves away, or when its signal is gone.
- Never unlocks it: use Touch ID, your password or "Unlock with Apple Watch".
- Checks that the screen really locked, and warns you if it did not.
- Optionally tells your phone and watch when it locks (through Pushover), and locks a paired
  Windows PC at the same time.
- Signed with a Developer ID and notarized by Apple. It can check for new versions and
  install them when you say so.

## Requirements

- A Mac with Apple silicon (M1 or later). Intel Macs are not supported.
- macOS 14 Sonoma or later
- An iPhone or Apple Watch signed in to the same Apple Account as the Mac works best: macOS
  then recognises the device even though its Bluetooth address changes regularly for privacy.

## Install

1. Download `MacBook-Lock-<version>.zip` from the
   [latest release](https://github.com/reuteras/MacBook-lock/releases/latest) and unzip it.
2. Move **MacBook Lock** to Applications and open it. macOS asks for Bluetooth access the
   first time; allow it.

If you want to check the download, the release also has a `.sha256` file:
`shasum -a 256 -c MacBook-Lock-<version>.zip.sha256` should print `OK`.

## Setup

<img src="docs/images/menu-no-device.png" alt="The MacBook Lock menu before a device is chosen" width="302">

1. Click the lock icon in the menu bar, then **Settings…**.
2. Hold your iPhone or Apple Watch right next to the Mac. Your device should be at the top
   of the list, with the strongest signal (for example -40 dBm). Click **Use**.
3. Click **Measure Signal…** in the menu (or **Measure…** in Settings). The window shows
   the current signal in large numbers you can read from across the room: green when near,
   orange close to the threshold, red where it would lock. Click **Measure**, walk to the
   spot where the Mac should lock within 10 seconds, and stand still while it measures for
   10 seconds. A sound marks the start and the end. Back at the Mac, click **Use … dBm** to
   set the suggested threshold (a few dB above the average at that spot, so it locks there
   reliably). Automatic locking is paused while it measures.
4. Turn on **Open at login**.
5. Optional: turn on **Check for new versions once a day** under **Updates** (see
   [Updates](#updates)).

<p>
  <img src="docs/images/settings-top.png" alt="Settings: the list of nearby devices and when to lock" width="479">
  <img src="docs/images/settings-bottom.png" alt="Settings: Pushover keys, emergency override, updates and general" width="471">
</p>

From the menu bar you can also pause the app (for 15 minutes, 1 hour or 4 hours) and lock
the screen immediately.

Menu bar icons:

| Icon                                                                                                                                                                                                                                                             | Meaning                              |
| ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------ |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/icons/lock.shield-dark.png"><img src="docs/images/icons/lock.shield-light.png" alt="Shield with lock" width="22"></picture>                                                            | Device near, guarding                |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/icons/figure.walk-dark.png"><img src="docs/images/icons/figure.walk-light.png" alt="Walking figure" width="22"></picture>                                                              | Device away, lock countdown running  |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/icons/antenna.radiowaves.left.and.right.slash-dark.png"><img src="docs/images/icons/antenna.radiowaves.left.and.right.slash-light.png" alt="Crossed-out antenna" width="22"></picture> | Searching / out of range             |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/icons/lock.open-dark.png"><img src="docs/images/icons/lock.open-light.png" alt="Open lock" width="22"></picture>                                                                       | Disabled, paused or no device chosen |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/icons/lock.slash-dark.png"><img src="docs/images/icons/lock.slash-light.png" alt="Crossed-out lock" width="22"></picture>                                                              | Emergency override active            |

## How it works

1. You pick your iPhone or Apple Watch from a list of nearby Bluetooth devices.
2. The app connects to it and reads the signal strength (RSSI) every two seconds. When it
   cannot connect, it uses the strength of the device's Bluetooth advertisements instead.
3. Readings are averaged over the last five samples, because Bluetooth signal strength is noisy.
4. The screen locks when:
   - the averaged signal stays at or below the **lock threshold** (default -80 dBm) for the
     **delay** (default 10 s), or
   - no signal is received at all for the **out-of-range timeout** (default 60 s, can be turned off).
5. After a lock the app waits until your device is clearly near again (6 dB above the threshold)
   before it can lock again. If you unlock the Mac while your phone is still in another room,
   it does not keep locking you out.

The screen is locked the same way as Control-Command-Q, so it locks immediately, whatever
your "Require password after sleep" setting. After each lock, also **Lock Now**, the app asks
macOS whether the screen really is locked. The "locked" notifications are sent only once macOS
confirms it, normally within a second. If the screen is still not locked after 3 seconds, the
app puts the display to sleep, posts a notification and (if set up) sends a Pushover alert
that the Mac did not lock. If a future macOS removes the immediate lock, the menu shows a
warning: then set **Lock Screen › Require password after screen saver begins or display is
turned off** to **Immediately**.

## Log and notifications

Everything the app does is logged: start, device chosen, Bluetooth connects and disconnects,
near/away changes, every lock with its reason, and every lock it skipped and why (disabled,
paused, already locked, override).

- File: `~/Library/Logs/MacBookLock/MacBookLock.log` (kept under 1 MB, the previous one is
  `MacBookLock.log.1`). Settings has buttons to open it or show it in Finder; Console.app
  also lists it under Log Reports.
- System log: `log stream --predicate 'subsystem == "io.github.reuteras.MacBookLock"'`

After each lock the app posts a notification ("MacBook locked … device moved away"), so you
see on the lock screen why the Mac was locked. Turn it off in Settings. macOS asks once for
permission to show notifications.

## Notifications on iPhone and Apple Watch (Pushover)

The app can also send a [Pushover](https://pushover.net) notification when it locks the Mac,
so you get it on your iPhone and Apple Watch while you are away. Pushover is a paid app (a
one-time purchase per platform after a 30-day trial).

1. Install Pushover on the iPhone (the Apple Watch app comes with it) and log in.
2. Copy your **user key** from the front page of pushover.net.
3. [Create an application](https://pushover.net/apps/build), for example "MacBook Lock", and
   copy its **API token**.
4. In **Settings › Pushover**, paste both keys, click **Save keys**, then **Send test**.
5. Turn on **Send a Pushover notification when the screen is locked**.

How it behaves:

- The screen is always locked first; the notification is sent afterwards. A slow or missing
  network never delays a lock.
- Network and server errors are retried twice (after 5 and 30 seconds). Every attempt and its
  result is written to the log.
- You are also notified when automatic locking is switched off, so someone at your unlocked
  Mac cannot quietly turn it off: when it is turned off or paused, when the chosen device is
  forgotten, when MacBook Lock is quit from its menu, when the iCloud override appears, and
  when the override stops a lock.
- If a lock did not take effect, you get a "did NOT lock" alert.
- On the first launch of a new version, the app checks once that Pushover can be reached and
  the keys are valid. This uses Pushover's key check, so nothing shows on your phone, and if a
  firewall asks about the new version, it asks while you are at the Mac instead of when the
  first real alert has to go out. If Pushover cannot be reached, or an alert could not be sent, the menu and
  Settings show a warning until one gets through (**Send test** in Settings checks it).
- Every release has the same Developer ID signature, so a firewall such as Little Snitch
  recognises new versions. If it asks, MacBook Lock needs `api.pushover.net`, and
  `api.github.com` and `github.com` for updates.
- **Priority** chooses Quiet (no sound), Normal or High (sounds even during quiet hours set in
  the Pushover app).
- The keys are stored in your login keychain, not in the preferences file. The app reads them
  once at launch. If macOS asks whether MacBook Lock may use them, choose **Always Allow**.

## Updates

To see which version you have, click the lock icon in the menu bar: the version is under
the name, for example "Version 0.3.0 (42)". The number in brackets is the build number. It is
also in **Settings › Updates**, at the start of every run in the [log](#log-and-notifications),
and in Finder (select the app, then **File › Get Info**).

### Automatic update check

MacBook Lock can look for new versions on GitHub. It is off by default.

1. Open **Settings › Updates** and turn on **Check for new versions once a day**. Or click
   **Check for Updates…** in the menu (or **Check Now** in Settings) whenever you like.
2. When there is a newer release, a message shows its version and release notes, with three
   choices:
   - **Install and Restart** downloads and installs it (see below).
   - **Later** does nothing now. The menu shows "Update available" so you can install it from
     there.
   - **Skip This Version** stops the daily check offering that version. A check you start
     yourself still shows it, and Settings has a button to forget the skipped version.

The check asks `api.github.com` for the latest release of this repository. It sends no
personal data and downloads nothing until you click **Install and Restart**. Prereleases are
never offered.

What **Install and Restart** does:

1. Downloads the release ZIP and its `.sha256` file from this repository's GitHub releases
   page (no other address is accepted), and checks that the ZIP matches the checksum.
   A download larger than 50 MiB is stopped (a release is under 1 MB).
2. Unpacks it (stopping at 200 MiB or 60 seconds) and checks the app inside: signed with the
   release Developer ID and notarized by Apple, bundle identifier
   `io.github.reuteras.MacBookLock`, the expected version, and an Apple silicon build.
3. Quits MacBook Lock. A small helper script then replaces the app where it is installed
   (normally `/Applications/MacBook Lock.app`) and opens the new version.

If a step fails, the installed version is left as it was and you see why. If replacing the
app fails half way, the script puts the old version back. If even that fails, it keeps the
old version and writes in the log where it is, so you can move it back by hand. Every step
is written to the [log](#log-and-notifications). The update can only be installed if your
user account may write to the folder the app is in. If it may not, update by hand.

Together the checks prove that the update is complete, came from this repository's releases
page over HTTPS, and was signed by the release team and notarized by Apple.

Bluetooth access, the keychain permission and **Open at login** are kept across updates,
because every release has the same signature. (Coming from version 0.4.5 or older, macOS asks
once more.)

### Other update checkers

Each release also has an `appcast.xml`, the update feed format of the Sparkle framework, and
the app names it in its `Info.plist` (`SUFeedURL`). Apps such as
[Latest](https://max.codes/latest) use it to show when a new version of MacBook Lock is out.
MacBook Lock does not use Sparkle itself, so install the update with **Install and Restart**
in MacBook Lock, not from the other app.

### Updating by hand

1. Download the new `MacBook-Lock-<version>.zip` from the
   [Releases](https://github.com/reuteras/MacBook-lock/releases) page and unzip it.
2. Quit MacBook Lock (menu › **Quit**).
3. Replace the old app: drag the new **MacBook Lock** to Applications and choose **Replace**,
   or in Terminal:

   ```sh
   rm -rf "/Applications/MacBook Lock.app"
   mv ~/Downloads/"MacBook Lock.app" /Applications/
   ```

4. Open MacBook Lock. Your settings and chosen device are kept.

## Lock a Windows PC too (Peer Lock)

MacBook Lock can tell one Windows PC on the same local network to lock whenever it locks the
Mac. The PC needs the small [Windows Lock](https://github.com/reuteras/Windows-Lock) tray app.
Windows Lock uses only what this app sends it: it has no Bluetooth code and never talks to
your phone or watch.

When the PC locks:

- When MacBook Lock locks the Mac because you walked away, also if the Mac's screen was already
  locked.
- When you choose **Lock Now** in the menu.

When it does **not** lock: when you lock the Mac yourself (Control-Command-Q, hot corner),
when the Mac sleeps, when automatic locking is paused, off or overridden, and when the PC stops
hearing from the Mac. The PC's own idle lock still works as usual.

Set it up:

1. On the PC, install and start Windows Lock, and allow its firewall rule (Private networks
   only) when it asks. (Versions up to 0.4.1 are still called MacBook Lock Agent on the PC.)
2. On the Mac, open **Settings › Windows PC** and turn on **Lock my Windows PC when MacBook
   Lock locks this Mac**. The first time, macOS asks to let MacBook Lock find devices on the
   local network: allow it.
3. On the PC, choose **Pair with Mac…** in Windows Lock's tray menu. It shows the PC's name and
   address and waits for 2 minutes.
4. On the Mac, click **Pair with a Windows PC…**, type that name or address, and click
   **Pair**.
5. Both screens show a 6-digit code. Click **Codes match** on both only if the codes are the
   same. If they differ, click **Codes differ**: another device may be trying to get in
   between.
6. Click **Send test**: the PC shows a message and does not lock.

How it works and why it is safe:

- Peer Lock is off until you turn it on. Until then the app opens no network connection for it.
- Messages go over UDP port 47820 on the local network only, encrypted and authenticated
  (AES-256-GCM) with a key only the Mac and the PC have. Messages can only make the PC lock,
  never unlock it. The Mac never listens on a network port; Windows Lock listens only once it is
  paired or while its pairing window is open.
- Pairing creates the key with a key exchange (ECDH P-256). Comparing the codes proves that no
  other device sits in between: someone on your network who tries gets a 1 in a million chance
  per attempt, and only while you are pairing.
- The key is stored in the login keychain on this Mac only (not in iCloud Keychain).
- The menu shows the PC's state: Connected, Not responding, or "The PC did not lock" if the PC
  reports that locking failed. You also get a notification when it did not lock.
- Windows Lock's tray menu can pause locking on the PC for 15 minutes, 1 hour or 4 hours. The Mac
  then shows "PC paused until …". Lock Now still locks a paused PC.

The full design and the security analysis are in [docs/peer-lock.md](docs/peer-lock.md).

## Emergency override (iCloud Drive)

In case a bug makes the app lock the Mac when it should not, there is an off switch you can
use even when you cannot get into the Mac:

1. On your iPhone open **Files › iCloud Drive** and create a folder named
   **`MacBookLock-disable`** at the top level. (A file with that name works too.)
2. Once iCloud has synced it to the Mac, the app stops locking automatically. It checks for the
   override every 5 seconds and again right before every lock. The menu bar icon changes to a
   crossed-out lock, and the menu says why.
3. Delete the folder to turn automatic locking back on.

**Lock Now** in the menu still works while the override exists. If the app cannot look in
iCloud Drive (iCloud Drive off, or macOS asked for permission and it was denied), it keeps
locking as normal and shows a warning in the menu and in Settings, so check once after
installing that Settings shows "Not present: locking allowed".

## Privacy

MacBook Lock has no account, no analytics and no server of its own. It talks to:

- your iPhone or Apple Watch over Bluetooth, only to read the signal strength;
- `api.pushover.net`, only if you set up Pushover;
- `api.github.com` and `github.com`, only if you turn on the update check, click
  **Check for Updates…** or install an update;
- your paired Windows PC on the local network, only if you turn on Peer Lock.

Settings stay on the Mac, the Pushover and Peer Lock keys in the login keychain, and the log
in your Library folder, readable only by you.

## Troubleshooting

- **It does not lock when I walk away.** Measure the signal again where it should lock
  (**Measure Signal…**) and use the suggested threshold. Check that MacBook Lock is enabled and
  not paused, and that the [emergency override](#emergency-override-icloud-drive) does not exist.
  The [log](#log-and-notifications) says why each lock happened or was skipped.
- **It locks while I am at the Mac.** Lower the threshold (for example from -80 to -85 dBm) or
  make the delay longer. Keep the phone in the same place while you measure, since a phone in
  a pocket gives a weaker signal than one on the desk.
- **My device is not in the list.** Hold it next to the Mac and make sure Bluetooth is on. Check
  **System Settings › Privacy & Security › Bluetooth** for MacBook Lock. Turn off **Show only
  Apple devices** to see everything nearby.
- **The device disappears after a while.** iPhones and Apple Watches change their Bluetooth
  address for privacy. macOS can follow the change when the device uses the same Apple Account
  as the Mac.
- **Pushover alerts do not arrive.** Click **Send test** in Settings. The menu and Settings show
  a warning while alerts cannot be sent, and the log has the details.

## Tips and limitations

- Signal strength depends on walls, your body and where the phone is. Expect to tune the
  threshold; -75 to -85 dBm is a typical range for "a few metres away".
- If the phone runs out of battery or Bluetooth is turned off on it, the Mac locks after the
  out-of-range timeout. Turn that option off if this is a nuisance.
- When the Mac sleeps, the timers restart on wake so the device has time to reconnect.
- This is a convenience lock, not a way to prove who you are. Someone near the Mac with Bluetooth
  equipment can relay your phone's signal, or imitate the device, and so keep an already
  unlocked Mac from locking (it can never unlock it). An iPhone or Apple Watch on your Apple
  Account is much harder to imitate than other devices, whose Bluetooth address never changes;
  Settings marks those devices. Lock the Mac yourself (Control-Command-Q) when it matters.

## Uninstall

1. In Settings, turn off **Open at login**, then quit MacBook Lock from its menu.
2. Move **MacBook Lock** from Applications to the Trash.
3. To remove its settings and log as well:

   ```sh
   defaults delete io.github.reuteras.MacBookLock
   rm -rf ~/Library/Logs/MacBookLock
   ```

4. In Keychain Access, search for **MacBook Lock** and delete the items it finds (the Pushover
   keys and the Peer Lock key).

## For developers

Building from source, tests, the project layout, the specifications and how releases are made:
see [CONTRIBUTING.md](CONTRIBUTING.md). To report a security problem privately, see
[SECURITY.md](SECURITY.md).

## License

MIT, see [LICENSE](LICENSE).
