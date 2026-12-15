# MacBook-lock

<img src="Resources/AppIcon/AppIcon-1024.png" alt="MacBook Lock icon" width="128">

A small macOS menu bar app that locks your MacBook when you walk away and forget to lock it.
It follows the Bluetooth signal of your iPhone or Apple Watch: when the signal gets weak
(you walked away) or disappears, the screen locks.

It never unlocks the Mac for you. Use Touch ID, your password or the built-in
"Unlock with Apple Watch" for that.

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
your "Require password after sleep" setting.

## Requirements

- A Mac with Apple silicon (M1 or later). Intel Macs are not supported.
- macOS 14 Sonoma or later
- Xcode 16 or later, or its command-line tools (`xcode-select --install`), to build it (Swift 6)
- An iPhone or Apple Watch signed in to the same Apple Account as the Mac works best: macOS
  then recognises the device even though its Bluetooth address changes regularly for privacy.

## Download

Ready-built versions are on the [Releases](https://github.com/reuteras/MacBook-lock/releases)
page. Unzip, move **MacBook Lock** to Applications and open it. If the release notes say the
build is not notarized, run this once before opening it:

```sh
xattr -dr com.apple.quarantine "/Applications/MacBook Lock.app"
```

## Build and install

```sh
git clone https://github.com/reuteras/MacBook-lock.git
cd MacBook-lock
scripts/build-app.sh
cp -R "build/MacBook Lock.app" /Applications/
open "/Applications/MacBook Lock.app"
```

The app is ad-hoc signed, which is enough to run it on your own Mac. macOS asks for
Bluetooth access the first time; allow it. (After rebuilding you may be asked again.)

## Setup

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

From the menu bar you can also pause the app (for 15 minutes, 1 hour or 4 hours) and lock
the screen immediately.

Menu bar icons:

| Icon                | Meaning                              |
| ------------------- | ------------------------------------ |
| shield with lock    | Device near, guarding                |
| walking figure      | Device away, lock countdown running  |
| crossed-out antenna | Searching / out of range             |
| open lock           | Disabled, paused or no device chosen |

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
- You are also notified when the iCloud override stops a lock, so a forgotten override does
  not leave the Mac open without you knowing.
- **Priority** chooses Quiet (no sound), Normal or High (sounds even during quiet hours set in
  the Pushover app).
- The keys are stored in your login keychain, not in the preferences file. The app reads them
  once at launch. The release builds are not signed with a Developer ID, so after installing a
  new version macOS may ask once whether MacBook Lock may use them: choose **Always Allow**.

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

## Tips and limitations

- Signal strength depends on walls, your body and where the phone is. Expect to tune the
  threshold; -75 to -85 dBm is a typical range for "a few metres away".
- If the phone runs out of battery or Bluetooth is turned off on it, the Mac locks after the
  out-of-range timeout. Turn that option off if this is a nuisance.
- When the Mac sleeps, the timers restart on wake so the device has time to reconnect.

## Making a release

The `Release` workflow tests, builds the app for Apple silicon and publishes it as a
GitHub release with a ZIP file and its SHA-256. Start it either way:

- **From the Actions tab** (works in the GitHub mobile app too): open **Actions → Release →
  Run workflow**, keep the branch on `main`, enter a version such as `0.1.0` and run it. The
  tag `v0.1.0` is created on the commit that was built. The run stops early if the tag
  already exists.
- **By pushing a tag:**

  ```sh
  git tag v0.1.0
  git push origin v0.1.0
  ```

Tags with a hyphen (for example `v0.2.0-beta.1`) become prereleases. The app is ad-hoc
signed unless you add a Developer ID certificate and notarization credentials as repository
secrets; the list is at the top of `.github/workflows/release.yml`.

## Project layout

| Path                       | Contents                                                                                                                                                                                               |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `Sources/ProximityCore`    | The decision logic (smoothing, thresholds, timers). Platform independent.                                                                                                                              |
| `Tests/ProximityCoreTests` | Unit tests for the decision logic (`swift test`, also runs on Linux).                                                                                                                                  |
| `Sources/MacBookLock`      | The macOS app: Bluetooth (CoreBluetooth), screen lock, SwiftUI menu bar UI.                                                                                                                            |
| `Resources/Info.plist`     | App bundle settings, including the Bluetooth usage text.                                                                                                                                               |
| `Resources/AppIcon`        | App icon: `AppIcon.svg` is the source, `AppIcon.icns` is what the bundle uses.                                                                                                                         |
| `scripts/make_icns.py`     | Rebuilds `AppIcon.icns` from PNG renders of the SVG (instructions inside).                                                                                                                             |
| `scripts/build-app.sh`     | Builds `build/MacBook Lock.app`.                                                                                                                                                                       |
| `.github/workflows`        | `build.yml` tests every push; `lint.yml` runs super-linter and SwiftLint; `osv-scanner-scheduled.yml` checks dependencies for known vulnerabilities daily; `release.yml` publishes releases from tags. |
| `.swiftlint.yml`           | SwiftLint rules. Run locally with `swiftlint lint --strict`.                                                                                                                                           |

## License

MIT, see [LICENSE](LICENSE).
