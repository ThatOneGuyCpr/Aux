# Aux

A personal podcast app for iPhone, styled after Apple Music. Runs inside LiveContainer, sideloaded with a free Apple account.

## Build

Every push to `main` runs GitHub Actions on a macOS runner, generates the Xcode project with XcodeGen (`project.yml`), builds an unsigned IPA and publishes it as a release titled "Aux <version>". Bump `MARKETING_VERSION` in `project.yml` and add a matching `## <version>` section to `CHANGELOG.md` for the release notes.

## Install

Download `Aux.ipa` from the latest release and install it in LiveContainer.

## Status

See `CHANGELOG.md`. Background audio and lock screen controls were confirmed working in LiveContainer in 0.1.0.
