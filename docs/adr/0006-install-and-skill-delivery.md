---
status: accepted
---

# Install with one local script that signs the permission host, with skills linked by it or delivered by a plugin

GrannySwift's `granny` runs inside a `Granny.app` permission host, and macOS ties privacy grants (Contacts, Full Disk Access, Accessibility, Automation) to the app's code signature. An install route must keep those grants across rebuilds and upgrades. It must also deliver the skills that describe `granny` to several coding agents, without letting a skill drift from the binary it describes and without loading a skill twice.

## Considered Options

- **One install script that builds, signs with a persistent local certificate, and links shipped skills from inside `Granny.app` (chosen):** One mechanism installs the binary and its skills together. Grants survive every rebuild because the signature stays anchored to the same certificate. Updating means pulling the repository and running the script again.
- **A Homebrew formula that builds from source:** Rejected for now. Homebrew re-signs installed binaries ad hoc, which pins privacy grants to one build's content hash, so every upgrade asks for permissions again.
- **Notarized prebuilt releases through GitHub Releases and a Homebrew tap:** Deferred until a Developer ID certificate is available. This route gives automatic updates and lasting grants, but it needs a paid certificate, notarization and a release pipeline.
- **A thin Claude Code plugin that delivers Shipped Skills while the same script installs the binary (chosen as a peer route):** `.claude-plugin` exposes `skills/`, and its `granny-setup` skill runs `scripts/install-macos.sh --no-link-skills`, so skills are not linked a second time. `granny doctor` reports `version` and `commit` to catch a binary that lags the plugin checkout.
- **Installing shipped skills from the repository's GitHub default branch with a skills installer:** Rejected because a skill could run ahead of the installed binary, and the install route would live outside this repository.

## Consequences

- Grants bind once to the locally signed `Granny.app` and survive rebuilds, with no paid certificate.
- `granny` does not update itself or through a package manager: the user pulls and runs the script again.
- Shipped skills in `skills/` stay outside the repository's own agent skill folders, so opening the repository does not load them twice.
- Two peer routes exist: the standalone script, which links skills itself, and the plugin-guided route, where the plugin delivers skills and the script installs `Granny.app` and `granny` only.
- After a plugin update, `granny doctor` is the check that the installed binary matches the checkout.
- The installer changes only links it created, so moving from an earlier tool's skill of the same name is an explicit step.

## Changelog

- Added the thin plugin-guided install route as a peer of the standalone `scripts/install-macos.sh`: `.claude-plugin` delivers the Shipped Skills (`photos`, `texting`, `transcribe`, `granny-setup`), `scripts/install-macos.sh --no-link-skills` installs the signed `Granny.app` Permission Host and `granny` CLI, and `granny doctor` version and commit reporting detects drift between binary and skills.
- Recorded the verified build prerequisites: the installer needs Swift 6.2 or later and a passing `swift build --version` preflight, and does not require `/Applications/Xcode.app`, so a healthy Command Line Tools release works. On macOS 26, current Command Line Tools (Swift 6.3.3) ship a `swift-package` that fails to load `BuildServerProtocol.framework` with a `dyld` error; the preflight detects it and directs the user to select Xcode (Swift 6.4 or later) with `xcode-select` or `DEVELOPER_DIR`, or to reinstall matching Command Line Tools.
- Raised installer preflight prerequisites to macOS 27, the macOS 27 SDK, and Swift 6.4 or later ([ADR 0009](./0009-macos-27-deployment-floor.md)).
