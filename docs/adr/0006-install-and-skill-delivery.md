---
status: accepted
---

# Install with one local script that signs the permission host and links its shipped skills

GrannySwift's `granny` runs inside a `Granny.app` permission host, and macOS ties privacy grants (Contacts, Full Disk Access, Automation) to the app's code signature. An install route must keep those grants across rebuilds and upgrades. It must also deliver the skills that describe `granny` to several coding agents, without letting a skill drift from the binary it describes and without loading a skill twice.

## Considered Options

- **One install script that builds, signs with a persistent local certificate, and links shipped skills from inside `Granny.app` (chosen):** One mechanism installs the binary and its skills together. Grants survive every rebuild because the signature stays anchored to the same certificate. Updating means pulling the repository and running the script again.
- **A Homebrew formula that builds from source:** Rejected for now. Homebrew re-signs installed binaries ad hoc, which pins privacy grants to one build's content hash, so every upgrade asks for permissions again.
- **Notarized prebuilt releases through GitHub Releases and a Homebrew tap:** Deferred until a Developer ID certificate is available. This route gives automatic updates and lasting grants, but it needs a paid certificate, notarization and a release pipeline.
- **Installing shipped skills from the repository's GitHub default branch with a skills installer:** Rejected because a skill could run ahead of the installed binary, and the install route would live outside this repository.

## Consequences

- Grants bind once to the locally signed `Granny.app` and survive rebuilds, with no paid certificate.
- `granny` does not update itself or through a package manager: the user pulls and runs the script again.
- Shipped skills in `skills/` stay outside the repository's own agent skill folders, so opening the repository does not load them twice.
- The installer changes only links it created, so moving from an earlier tool's skill of the same name is an explicit step.
