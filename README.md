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
your "Require password after sleep" setting. A few seconds after each lock the app asks macOS
whether the screen really is locked. If it is not, it puts the display to sleep, posts a
notification and (if set up) sends a Pushover alert. If a future macOS removes the immediate
lock, the menu shows a warning: then set **Lock Screen › Require password after screen saver
begins or display is turned off** to **Immediately**.

## Requirements

- A Mac with Apple silicon (M1 or later). Intel Macs are not supported.
- macOS 14 Sonoma or later
- Xcode 16 or later, or its command-line tools (`xcode-select --install`), to build it (Swift 6)
- An iPhone or Apple Watch signed in to the same Apple Account as the Mac works best: macOS
  then recognises the device even though its Bluetooth address changes regularly for privacy.

## Install

### Download a release

Ready-built versions are on the [Releases](https://github.com/reuteras/MacBook-lock/releases)
page.

1. Download `MacBook-Lock-<version>.zip` and unzip it.
2. Move **MacBook Lock** to Applications.
3. Check the release notes. If they say **Signed with a Developer ID and notarized by Apple**,
   skip this step. Otherwise the build is ad-hoc signed, and macOS refuses to open it until
   you remove the quarantine flag. Run this once:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/MacBook Lock.app"
   ```

4. Open **MacBook Lock**. macOS asks for Bluetooth access the first time; allow it.

If you want to check the download, the release also has a `.sha256` file:
`shasum -a 256 -c MacBook-Lock-<version>.zip.sha256` should print `OK`.

### Build from source

```sh
git clone https://github.com/reuteras/MacBook-lock.git
cd MacBook-lock
scripts/build-app.sh
cp -R "build/MacBook Lock.app" /Applications/
open "/Applications/MacBook Lock.app"
```

The app is ad-hoc signed, which is enough to run it on your own Mac. A build you made
yourself is not quarantined, so the `xattr` step is not needed. The build gets its version
from the newest release tag (`v0.3.0` gives 0.3.0), so it matches the release it is based on;
`VERSION=1.2.3 scripts/build-app.sh` sets another one. macOS asks for Bluetooth
access the first time; allow it. (After rebuilding you may be asked again.)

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
5. Optional: turn on **Check for new versions once a day** under **Updates** (see
   [Updates](#updates)).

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
- You are also notified when automatic locking is switched off, so someone at your unlocked
  Mac cannot quietly turn it off: when it is turned off or paused, when the chosen device is
  forgotten, when MacBook Lock is quit from its menu, when the iCloud override appears, and
  when the override stops a lock.
- If a lock did not take effect, you get a "did NOT lock" alert.
- On the first launch of a new version, the app checks once that Pushover can be reached and
  the keys are valid. This uses Pushover's key check, so nothing shows on your phone. A firewall
  such as Little Snitch sees a new version as a new program and asks again; this check makes it
  ask right after the update, while you are at the Mac, instead of when the first real alert
  has to go out. If Pushover cannot be reached, or an alert could not be sent, the menu and
  Settings show a warning until one gets through (**Send test** in Settings checks it).
- Builds signed with a Developer ID keep the same identity from one version to the next, so a
  firewall should stop asking after every update. With ad-hoc signed builds in Little Snitch,
  you can stop it asking by setting **Require** to **Path (No Identity Check)** in the rules
  for MacBook Lock, and limiting the rules to `api.pushover.net`, `api.github.com` and
  `github.com`. Change it back to the default identity check once you run a signed build.
- **Priority** chooses Quiet (no sound), Normal or High (sounds even during quiet hours set in
  the Pushover app).
- The keys are stored in your login keychain, not in the preferences file. The app reads them
  once at launch. With an ad-hoc signed build, macOS may ask once after every new version
  whether MacBook Lock may use them: choose **Always Allow**. With a Developer ID build it asks
  once more, when you move from an ad-hoc build, and then not again.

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
2. Unpacks it and checks the app inside: valid code signature, bundle identifier
   `io.github.reuteras.MacBookLock`, the expected version, and an Apple silicon build. If your
   installed copy is signed with a Developer ID, the new one must be signed by the same team.
   If that is the release team, the new one must also be a Developer ID build notarized by
   Apple. An ad-hoc signed copy accepts a Developer ID build only from the release team.
3. Quits MacBook Lock. A small helper script then replaces the app where it is installed
   (normally `/Applications/MacBook Lock.app`), runs the same
   `xattr -dr com.apple.quarantine` command as in [Install](#install) on it (needed for
   ad-hoc signed builds, harmless for notarized ones), and opens the new version.

If a step fails, the installed version is left as it was and you see why. If replacing the
app fails half way, the script puts the old version back. Every step is written to the
[log](#log-and-notifications). The update can only be installed if your user account may
write to the folder the app is in. If it may not, update by hand.

For an ad-hoc signed build the checks prove that the download is complete and came from this
repository's releases page over HTTPS, but not who built it. Once you run a Developer ID build,
they also prove that the update was signed by the release team and notarized by Apple.

With ad-hoc signed builds, macOS may ask again for Bluetooth access after every update, and
once whether MacBook Lock may use the Pushover keys in the keychain: choose **Always Allow**.
macOS ties these permissions to the build's signature. A Developer ID signature stays the same
from one version to the next, so after the first Developer ID build (which asks one last
time) updates keep them. **Open at login** stays on.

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

4. For an ad-hoc signed build (see [Install](#install)), remove the quarantine flag again:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/MacBook Lock.app"
   ```

5. Open MacBook Lock. Your settings and chosen device are kept.

If you build from source, `git pull`, run `scripts/build-app.sh` and copy the app to
Applications as in [Build from source](#build-from-source), after quitting the running app.

## Lock a Windows PC too (Peer Lock, experimental)

MacBook Lock can tell one Windows PC on the same local network to lock whenever it locks the
Mac. The PC needs the small MacBook Lock Agent tray app. The agent uses only what this app
sends it: it has no Bluetooth code and never talks to your phone or watch.

When the PC locks:

- When MacBook Lock locks the Mac because you walked away, also if the Mac's screen was already
  locked.
- When you choose **Lock Now** in the menu.

When it does **not** lock: when you lock the Mac yourself (Control-Command-Q, hot corner),
when the Mac sleeps, when automatic locking is paused, off or overridden, and when the PC stops
hearing from the Mac. The PC's own idle lock still works as usual.

Set it up:

1. On the PC, install and start MacBook Lock Agent, and allow its firewall rule (Private
   networks only) when it asks.
2. On the Mac, open **Settings › Windows PC** and turn on **Lock my Windows PC when MacBook
   Lock locks this Mac**. The first time, macOS asks to let MacBook Lock find devices on the
   local network: allow it.
3. On the PC, choose **Pair with Mac…** in the agent's tray menu. It shows the PC's name and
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
  never unlock it. The Mac never listens on a network port; the agent listens only once it is
  paired or while its pairing window is open.
- Pairing creates the key with a key exchange (ECDH P-256). Comparing the codes proves that no
  other device sits in between: someone on your network who tries gets a 1 in a million chance
  per attempt, and only while you are pairing.
- The key is stored in the login keychain on this Mac only (not in iCloud Keychain).
- The menu shows the PC's state: Connected, Not responding, or "The PC did not lock" if the PC
  reports that locking failed. You also get a notification when it did not lock.
- The agent's tray menu can pause locking on the PC for 15 minutes, 1 hour or 4 hours. The Mac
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

## Making a release

The `Release` workflow tests, builds the app for Apple silicon and publishes it as a
GitHub release with a ZIP file and its SHA-256. Start it either way:

- **From the Actions tab** (works in the GitHub mobile app too): open **Actions → Release →
  Run workflow** and keep the branch on `main`. Choose a **bump type** and run it: `patch`
  turns the newest release tag `v0.3.0` into `0.3.1`, `minor` into `0.4.0`, `major` into
  `1.0.0`. Prerelease tags are ignored when counting. To choose the version yourself, type it
  (for example `0.4.0-beta.1`) in the version field; the bump type is then ignored. The tag is
  created on the commit that was built. The run stops early if the tag already exists.
- **By pushing a tag:**

  ```sh
  git tag v0.1.0
  git push origin v0.1.0
  ```

The version number lives only in the Git tags: the workflow writes it into the built app's
`Info.plist`, and `Resources/Info.plist` keeps the placeholder `0.0.0`. Nothing has to be
bumped by hand before a release. Tags with a hyphen (for example `v0.2.0-beta.1`) become
prereleases.

### Signing with a Developer ID

Without signing secrets the release is ad-hoc signed. To sign it with a Developer ID and have
Apple notarize it (needs a paid Apple Developer Program membership):

1. In Xcode (**Settings › Accounts › Manage Certificates**) or on the Apple Developer
   site, create a **Developer ID Application** certificate. Only the Account Holder can.
   Export it from Keychain Access as a `.p12` file with a password.
2. In App Store Connect, under **Users and Access › Integrations › App Store Connect API**,
   create a key with the **Developer** role and download `AuthKey_<key ID>.p8`. It can be
   downloaded only once. Note the key ID and the issuer ID.
3. Set `releaseTeamID` in `Sources/MacBookLock/UpdateInstaller.swift` to your 10-character
   Team ID (shown in the certificate's name) and merge that change.
4. Add the repository secrets (**Settings › Secrets and variables › Actions**):

   | Secret                       | Value                                          |
   | ---------------------------- | ---------------------------------------------- |
   | `MACOS_CERTIFICATE`          | the `.p12` file, base64 encoded                |
   | `MACOS_CERTIFICATE_PASSWORD` | the `.p12` password                            |
   | `MACOS_SIGNING_IDENTITY`     | `Developer ID Application: Your Name (TEAMID)` |
   | `NOTARY_API_KEY`             | the `.p8` file, base64 encoded                 |
   | `NOTARY_KEY_ID`              | the key ID                                     |
   | `NOTARY_ISSUER_ID`           | the issuer ID                                  |

   To copy a file base64 encoded, run `base64 -i certificate.p12 | pbcopy` (or the `.p8`
   file) and paste it as the secret's value.

   Then delete the local `.p12` and `.p8` files, or keep them only in a password manager.

The workflow needs all six secrets: with only some of them, the release fails instead of
publishing a half-signed build. It also fails if the build's Team ID differs from
`releaseTeamID`, since installed copies would then refuse the next update. Before
publishing, it checks the signature, the stapled notarization ticket and Gatekeeper's
verdict (`spctl`).

## Project layout

| Path                         | Contents                                                                                                                                                                                               |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `Sources/ProximityCore`      | The decision logic (smoothing, thresholds, timers), plus parts of Pushover and the update check that need no network. Platform independent.                                                            |
| `Tests/ProximityCoreTests`   | Unit tests for `ProximityCore` (`swift test`, also runs on Linux).                                                                                                                                     |
| `Sources/PeerLink`           | Peer Lock protocol (experimental, off by default): frames, payloads, replay guard, pairing key exchange, lock policy. Platform independent.                                                            |
| `Tests/PeerLinkTests`        | Unit tests for `PeerLink`, including a vector generator and a randomized decoder test.                                                                                                                 |
| `Tests/PeerLinkVectors`      | `vectors.json`: shared test vectors for the Mac app and the Windows agent.                                                                                                                             |
| `Sources/MacBookLock`        | The macOS app: Bluetooth (CoreBluetooth), screen lock, update installer, SwiftUI menu bar UI.                                                                                                          |
| `docs/peer-lock.md`          | Specification for Peer Lock: the Mac tells one paired Windows PC to lock when the app locks the Mac.                                                                                                   |
| `Resources/Info.plist`       | App bundle settings, including the Bluetooth and local network usage texts.                                                                                                                            |
| `Resources/AppIcon`          | App icon: `AppIcon.svg` is the source, `AppIcon.icns` is what the bundle uses.                                                                                                                         |
| `Resources/social-preview.*` | GitHub social preview image; upload the PNG in **Settings → Social preview**.                                                                                                                          |
| `scripts/make_icns.py`       | Rebuilds `AppIcon.icns` from PNG renders of the SVG (instructions inside).                                                                                                                             |
| `scripts/build-app.sh`       | Builds `build/MacBook Lock.app`.                                                                                                                                                                       |
| `.github/workflows`          | `build.yml` tests every push; `lint.yml` runs super-linter and SwiftLint; `osv-scanner-scheduled.yml` checks dependencies for known vulnerabilities daily; `release.yml` publishes releases from tags. |
| `.swiftlint.yml`             | SwiftLint rules. Run locally with `swiftlint lint --strict`.                                                                                                                                           |

## License

MIT, see [LICENSE](LICENSE).
