# MacBook Lock security overhaul

- **Date** — 2026-12-19, Europe/Stockholm
- **Reviewer** — OpenAI Codex, GPT-6. The session did not expose a model snapshot ID.
- **Worktree branch** — `codex/security-overhaul`
- **Reviewed release baseline** — `main` at `930271f`, including merged PRs #33 and #34
- **Reviewed surfaces** — Developer ID signing, notarization, release automation and
  dependencies, updater downloads and installation, macOS locking and Bluetooth policy,
  preferences, Pushover and Peer Lock credential storage, local logs, Mac Peer Lock
  lifecycle, and companion command validation.
- **Coverage boundaries** — The Windows agent is maintained separately. This repository
  contains the companion specification and shared model and validator, with no deployed
  CloudKit transport to exercise. Peer Lock review covered application integration and
  state handling.

## Merged policy and signing changes

[PR #24](https://github.com/reuteras/MacBook-lock/pull/24) introduced Developer ID
signing and notarization. [PR #31](https://github.com/reuteras/MacBook-lock/pull/31)
pinned team `Z2QJJPYM6C`. [PR #32](https://github.com/reuteras/MacBook-lock/pull/32)
corrected the notarization secret name to `NOTARY_API_KEY`.
[PR #33](https://github.com/reuteras/MacBook-lock/pull/33), merged as `c8fa428`,
added the supported-version policy, private vulnerability reporting, release verification
instructions, and maintainer documentation. The issue forms direct security reports to
GitHub's private advisory intake. This gives maintainers a private reporting channel and
users a way to verify published releases. [Security policy](../SECURITY.md),
[issue intake](../.github/ISSUE_TEMPLATE/config.yml),
[contributor guide](../CONTRIBUTING.md).

[PR #34](https://github.com/reuteras/MacBook-lock/pull/34), merged as `930271f`,
attached the publishing job to the `release` environment. Pull request dry runs
use no environment. The GitHub API confirmed that the environment contains all six
expected signing-secret names and that the repository-level secret list is empty.
Secret values were outside the review. The environment permits the `main` branch
and `v*` tags. The active release-tag ruleset prevents updates and deletions of
`v*` tags. It has no separate rule restricting tag creation.

GitHub lists [v0.4.6](https://github.com/reuteras/MacBook-lock/releases/tag/v0.4.6) as
the latest stable release, describes it as Developer ID signed and notarized, and
resolves the tag to the PR #34 merge commit. The release workflow reported success
on that commit. [GitHub Actions run](https://github.com/reuteras/MacBook-lock/actions/runs/50462326513).

Independent artifact verification in the original review covered the published
[v0.4.6-rc.1](https://github.com/reuteras/MacBook-lock/releases/tag/v0.4.6-rc.1) ZIP.
It matched its SHA-256 and passed checks for Hardened Runtime, a secure timestamp,
the pinned Developer ID and bundle identity, the stapled Apple ticket, and Gatekeeper's
distribution verdict. [v0.4.5](https://github.com/reuteras/MacBook-lock/releases/tag/v0.4.5)
was ad-hoc signed. The v0.4.6 assessment above uses GitHub release and workflow metadata.

## Remaining findings and local hardening

The findings below apply to the merged baseline. The hardening described in this
section was implemented and exercised in the separate local worktree. This
documentation PR publishes the report only.

### High — Publishing could fall back to ad-hoc signing

The merged workflow can publish an ad-hoc app when all Apple secrets are absent.
It uses a workflow-wide write token and runs the build and signing steps in the same
job. PR #34 scopes deployment secret access through the environment.

The local workflow tests and builds with a read-only token. The protected job signs
the artifact from that run, requires all six secrets, and limits the signing identity
to a temporary keychain that is cleaned up in the signing step. A tag must point to a
commit on `main`. Publishing rechecks the tag's resolved commit and verifies the
packed app's Developer ID, team, bundle identity, notarization, staple, and Gatekeeper
verdict. Pull requests produce an ad-hoc build artifact. Local source builds may
still be ad-hoc. See the [release workflow](../.github/workflows/release.yml) and
[release setup](../CONTRIBUTING.md#signing-with-a-developer-id).

Platform references include [Apple's notarization instructions](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
and [GitHub's environment documentation](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments).

### High — Legacy updates could install without the pinned release identity

An ad-hoc copy could install another ad-hoc build. The SHA-256 file comes from the same
release as the ZIP and provides an integrity check. The installer also removed quarantine
metadata before opening the replacement.

The local updater requires an Apple-anchored Developer ID Application signature
from `Z2QJJPYM6C`, the signed identifier `io.github.reuteras.MacBookLock`, and
Apple notarization. The bundle version and Apple silicon architecture must match.
Downloads use exact release asset URLs and allow redirects only to GitHub's HTTPS asset
CDN. The updater preserves quarantine metadata. Older installed copies must receive
the hardened build before that local updater policy takes effect.
[Update installer](../Sources/MacBookLock/UpdateInstaller.swift),
[release parsing](../Sources/ProximityCore/UpdateCheck.swift),
[Apple code-signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/).

### Medium — An interrupted update could leave the app missing

The former shell installer moved the old bundle aside before moving the replacement
and could delete the backup after a failed restore. The local updater stages with
owner-only permissions. A second instance of the installed executable waits for the
parent to exit, rechecks the candidate and installed directory identity, and atomically
exchanges the two directories. An exchange failure preserves the installed path. A
failed reopen leaves the prior bundle in staging and records its location in the log.
[Update replacement](../Sources/MacBookLock/UpdateReplacement.swift).

### Medium — Screen lock success could be reported before verification

The automatic path sent a success notification before reading the session lock state.
An unverified unlock notification could suppress the delayed failure warning, and the
manual lock action skipped confirmation.

The local manual and automatic lock paths check the window server. Automatic success
notifications and the last-lock display require confirmation. Notifications about
session changes only prompt fresh checks. If the private immediate-lock call returns
an error, the app attempts display sleep. Saved RSSI and timeout settings load within
the ranges exposed by the UI. [Lock controller](../Sources/MacBookLock/LockController.swift),
[screen lock](../Sources/MacBookLock/ScreenLocker.swift),
[settings](../Sources/MacBookLock/Settings.swift).

### Medium — Credential saves and requests needed stricter handling

The Keychain code deleted old items before attempting replacement. Pushover stored its
two keys independently, could use unsaved values after a failed write, and used default
HTTP redirect handling for requests carrying credentials.

The local Keychain writes update items in place. Pushover reads legacy credentials and stores
the pair in a single item on the next successful save. It updates in-memory credentials
only after the save succeeds. Pushover requests refuse redirects, bound response size and
duration, and keep remote error text out of settings and logs.
[Keychain access](../Sources/MacBookLock/Keychain.swift),
[Pushover service](../Sources/MacBookLock/PushoverService.swift).

### Medium — Peer Lock work could outlive a pairing or link

A delayed retransmission could use the succeeding pairing or a restarted link.
Pairing expiry relied on a wall-clock timer rather than checking the deadline at each
decision. Link status and old ACK callbacks could persist during shutdown.

The local link shutdown discards pending retransmissions and clears the previous peer's ACK
and lock state. Unpairing cancels active pairing. Pairing expiry uses a monotonic clock
and is checked before accepting input or processing a response.
[Link lifecycle](../Sources/MacBookLock/PeerLinkService.swift),
[pairing](../Sources/MacBookLock/PeerPairing.swift).

### Low — Local logs disclosed activity and followed file links

The logs include device names, network addresses, paths and lock times. The local unified log
messages use private visibility. File logging creates owner-only files, tightens
permissions on existing owned logs, refuses symbolic and hard-linked targets, and
escapes embedded line breaks. [App logging](../Sources/MacBookLock/AppLog.swift),
[file logging](../Sources/ProximityCore/FileLog.swift).

## Remaining exposure and verification limits

- **Release operations.** Preserve the verified environment-only secret placement
  and tag update and deletion rules. Restrict release-tag creation to trusted actors
  and verify that tags resolve to reviewed commits on `main`. A deployment
  reviewer adds a separate approval when another maintainer is available.
- **Archive resources.** The compressed update is capped at 50 MiB. Extraction has
  a 64 MiB per-file limit and a 30-second timeout, with no strict aggregate expanded-size
  or entry-count budget. The Apple ZIP parser still runs before the app signature check.
- **Locking limitations.** Bluetooth proximity is a signal heuristic. The private
  immediate-lock API can change across macOS versions. Display sleep depends on the
  system setting to require the password immediately. The iCloud Drive emergency
  override remains an intentional way for the account holder to suspend automatic
  locking. Live Bluetooth, local notifications and lock-screen behavior were not
  exercised.
- **Companion integration.** The in-memory validator forgets deduplication and
  rate-limit state across a restart. Before wiring CloudKit into the Mac app, use a
  durable claim or replay record for commands and test retries around process exits.
- **Signed installation.** GitHub records a signed stable v0.4.6 from the merged
  workflow. The artifact tested locally was the prerelease, which the updater
  intentionally excludes. End-to-end installation and relaunch with the local
  updater and a signed stable build remain unverified.

## Verification of the local hardening

- All 161 Swift tests passed locally on Apple silicon with macOS 27.3 and Swift 6.4.4.
  New tests cover exact asset paths, redirect restrictions, private file modes,
  symlinks, hard links and log line boundaries.
- The release bundle built for arm64, was ad-hoc signed locally, and passed strict
  signature verification. The hardened installer rejected the real ad-hoc v0.4.5
  release and preserved the installed test bundle.
- The real Developer ID-signed v0.4.6-rc.1 artifact passed strict code-signing
  requirements, stapler validation, and `syspolicy_check distribution`.
- The release workflow passed `actionlint` and the build script passed
  `shellcheck`. OSV-Scanner reported no advisories for the two pinned Swift
  packages at review time.
- Further validation is left to CI, including SwiftLint, Linux tests, and a run of the
  local release workflow after it is submitted in a code PR.
