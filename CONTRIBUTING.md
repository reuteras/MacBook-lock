# Developing MacBook Lock

This file is for people who want to build MacBook Lock themselves, change it, or make a
release. To install and use the app, see the [README](README.md).

Bug reports and ideas are welcome as [issues](https://github.com/reuteras/MacBook-lock/issues).
For a security problem, do not open an issue: see [SECURITY.md](SECURITY.md).

## Requirements

- A Mac with Apple silicon (M1 or later) and macOS 14 Sonoma or later
- Xcode 16 or later, or its command-line tools (`xcode-select --install`), to build it (Swift 6)

## Build from source

```sh
git clone https://github.com/reuteras/MacBook-lock.git
cd MacBook-lock
scripts/build-app.sh
cp -R "build/MacBook Lock.app" /Applications/
open "/Applications/MacBook Lock.app"
```

A build from source is ad-hoc signed, which is enough to run it on your own Mac. It cannot
update itself from the releases: the updater accepts only builds signed by the release team,
so update it the same way, from source. The build gets its version
from the newest release tag (`v0.3.0` gives 0.3.0), so it matches the release it is based on;
`VERSION=1.2.3 scripts/build-app.sh` sets another one. macOS asks for Bluetooth
access the first time; allow it. (After rebuilding you may be asked again.)

To update a build from source, quit the running app, `git pull`, run `scripts/build-app.sh`
and copy the app to Applications again.

## Tests and linting

```sh
swift test
swiftlint lint --strict
```

`swift test` also runs on Linux: everything except the app itself (`Sources/MacBookLock`) is
platform independent, and CI tests it on both macOS and Linux. SwiftLint warnings fail CI, as
do the findings of [super-linter](https://github.com/super-linter/super-linter), which checks
Markdown, YAML, the workflows and the shell scripts.

## Pull requests

- Keep a pull request to one change, and describe what it changes and why.
- Run the tests and SwiftLint before you push.
- Update the README when the app behaves differently, and the spec in `docs/` when a protocol
  changes.
- Dependencies are kept to a minimum. A pull request that adds one should explain why the
  same thing cannot be done in a few lines of code. Versions are pinned exactly.

## Specifications

- [docs/peer-lock.md](docs/peer-lock.md): Peer Lock, where the Mac tells one paired Windows PC
  to lock when the app locks the Mac. Includes the security analysis.
- [docs/companion-app.md](docs/companion-app.md): the iPhone and Apple Watch companion app
  (draft).

## Project layout

| Path                         | Contents                                                                                                                                                                                               |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `Sources/ProximityCore`      | The decision logic (smoothing, thresholds, timers), plus parts of Pushover and the update check that need no network. Platform independent.                                                            |
| `Tests/ProximityCoreTests`   | Unit tests for `ProximityCore` (`swift test`, also runs on Linux).                                                                                                                                     |
| `Sources/PeerLink`           | Peer Lock protocol (off by default): frames, payloads, replay guard, pairing key exchange, lock policy. Platform independent.                                                                          |
| `Tests/PeerLinkTests`        | Unit tests for `PeerLink`, including a vector generator and a randomized decoder test.                                                                                                                 |
| `Tests/PeerLinkVectors`      | `vectors.json`: shared test vectors for the Mac app and the Windows agent.                                                                                                                             |
| `Sources/CompanionLink`      | Records and rules shared by the Mac app and the iPhone and Apple Watch companion. Platform independent.                                                                                                |
| `Tests/CompanionLinkTests`   | Unit tests for `CompanionLink`.                                                                                                                                                                        |
| `Sources/MacBookLock`        | The macOS app: Bluetooth (CoreBluetooth), screen lock, update installer, SwiftUI menu bar UI.                                                                                                          |
| `docs/`                      | Specifications, see [above](#specifications), and the README's screenshots in `docs/images`.                                                                                                           |
| `Resources/Info.plist`       | App bundle settings, including the Bluetooth and local network usage texts.                                                                                                                            |
| `Resources/AppIcon`          | App icon: `AppIcon.svg` is the source, `AppIcon.icns` is what the bundle uses.                                                                                                                         |
| `Resources/social-preview.*` | GitHub social preview image; upload the PNG in **Settings → Social preview**.                                                                                                                          |
| `scripts/make_icns.py`       | Rebuilds `AppIcon.icns` from PNG renders of the SVG (instructions inside).                                                                                                                             |
| `scripts/build-app.sh`       | Builds `build/MacBook Lock.app`.                                                                                                                                                                       |
| `.github/workflows`          | `build.yml` tests every push; `lint.yml` runs super-linter and SwiftLint; `osv-scanner-scheduled.yml` checks dependencies for known vulnerabilities daily; `release.yml` publishes releases from tags. |
| `.swiftlint.yml`             | SwiftLint rules. Run locally with `swiftlint lint --strict`.                                                                                                                                           |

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

Every release is signed with a Developer ID and notarized by Apple; without the signing
secrets the workflow refuses to publish. To set them up (needs a paid Apple Developer Program
membership):

1. In Xcode (**Settings › Accounts › Manage Certificates**) or on the Apple Developer
   site, create a **Developer ID Application** certificate. Only the Account Holder can.
   Export it from Keychain Access as a `.p12` file with a password.
2. In App Store Connect, under **Users and Access › Integrations › App Store Connect API**,
   create a key with the **Developer** role and download `AuthKey_<key ID>.p8`. It can be
   downloaded only once. Note the key ID and the issuer ID.
3. Set `releaseTeamID` in `Sources/MacBookLock/UpdateInstaller.swift` to your 10-character
   Team ID (shown in the certificate's name) and merge that change.
4. Add the secrets to the `release` environment (**Settings › Environments › release**).
   The environment may only be used from `main` and `v*` tags, so a branch or a pull
   request cannot read them. Create it there if it does not exist, with those two rules
   under **Deployment branches and tags**:

   | Secret                       | Value                                          |
   | ---------------------------- | ---------------------------------------------- |
   | `MACOS_CERTIFICATE`          | the `.p12` file, base64 encoded                |
   | `MACOS_CERTIFICATE_PASSWORD` | the `.p12` password                            |
   | `MACOS_SIGNING_IDENTITY`     | `Developer ID Application: Your Name (TEAMID)` |
   | `NOTARY_API_KEY`             | the `.p8` file, base64 encoded                 |
   | `NOTARY_KEY_ID`              | the key ID                                     |
   | `NOTARY_ISSUER_ID`           | the issuer ID                                  |

   To copy a file base64 encoded, run `base64 -i certificate.p12 | pbcopy` (or the `.p8`
   file) and paste it as the secret's value. From the command line:
   `base64 -i AuthKey_<key ID>.p8 | gh secret set NOTARY_API_KEY --env release`.

   Then delete the local `.p12` and `.p8` files, or keep them only in a password manager.

The workflow needs all six secrets, and publishes only a build that Apple has notarized. It
also fails if the build's Team ID differs from
`releaseTeamID`, since installed copies would then refuse the next update. Before
publishing, it checks the signature, the stapled notarization ticket and Gatekeeper's
verdict (`spctl`).

The first notarization for a new Developer ID team can take half an hour or more; later ones
usually take a few minutes.
