# Security policy

MacBook Lock locks your Mac, installs its own updates and, with Peer Lock, tells a Windows PC
to lock. A flaw in any of these matters, so reports are very welcome.

## Supported versions

Only the latest release gets security fixes. Prereleases and older versions do not: update
to the latest release first and check that the problem is still there.

## Reporting a vulnerability

Please report it privately, not in a public issue, a pull request or a discussion:

1. Open the [Security tab](https://github.com/reuteras/MacBook-lock/security) of this
   repository.
2. Click **Report a vulnerability** and describe the problem: what an attacker can do, what
   they need for it (for example physical access, the same network, or a Bluetooth device
   nearby), the steps to reproduce it, and the app and macOS versions.

Only you and the maintainer can see the report. This is a project maintained by one person in
their spare time, so answers are best effort. You should get a first reply within a week. When
a fix is released, the advisory is published and credits you, unless you prefer not to be
named.

## Scope

In scope, for example:

- The Mac does not lock when it should, or locks too late, because of a flaw in the app (not
  because of the settings or the Bluetooth signal).
- A way to turn off or pause automatic locking without access to the unlocked Mac, other than
  the documented [emergency override](README.md#emergency-override-icloud-drive).
- The update installer accepting a build that it should refuse, or running code from outside
  the release.
- Peer Lock: anything that makes the paired PC lock when it should not, keeps it from locking,
  or breaks the pairing or the encryption described in [docs/peer-lock.md](docs/peer-lock.md).
- The Pushover keys or the Peer Lock key leaking out of the keychain.
- The release workflow publishing something other than what was built from `main`.

Out of scope:

- Relaying or imitating the Bluetooth signal of your device to keep an unlocked Mac from
  locking. This is a known limitation, described in the README under
  [Tips and limitations](README.md#tips-and-limitations). The app never unlocks the Mac.
- Attacks that need an unlocked Mac, an administrator account or root on it.
- Problems in macOS, Bluetooth or Pushover themselves. Report those to Apple or Pushover.

## Verifying a release

Releases are signed with a Developer ID of team `Z2QJJPYM6C` and notarized by Apple. To check
a downloaded copy:

```sh
shasum -a 256 -c MacBook-Lock-<version>.zip.sha256
spctl --assess --verbose=2 "/Applications/MacBook Lock.app"
codesign -dv "/Applications/MacBook Lock.app" 2>&1 | grep TeamIdentifier
```

`spctl` should report `source=Notarized Developer ID`, and the Team ID should be
`Z2QJJPYM6C`. Builds of version 0.4.5 and earlier are ad-hoc signed and fail these checks.
