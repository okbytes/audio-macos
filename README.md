# Audio (macOS)

Audio plays files in place from any folder you choose—such as an iCloud Drive folder synced with `audio-ios`, a Google Drive folder, or a local directory. Each top-level subfolder appears under Folders in the sidebar, and Audio never copies or imports your files.

## Requirements

- An Apple silicon Mac running macOS 27 or later.
- To build from source: Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), and an Apple Development certificate. For another team, change `DEVELOPMENT_TEAM` in `project.yml`.

## Build, test and release

```sh
# Formatting, architecture lints, warning-free build and unit tests
./scripts/check.sh

# Build and install /Applications/Audio Dev.app from this checkout
./scripts/install-dev.sh

# Build, notarize, tag and publish to GitHub Releases
./scripts/release.sh 0.1.0

# Install or update /Applications/Audio.app from the latest release
./scripts/install.sh

# Or into ~/Applications, for a Mac where /Applications is managed
./scripts/install-user.sh

# Or on a Mac without a checkout:
gh api repos/okbytes/audio-macos/contents/scripts/install.sh \
  -H "Accept: application/vnd.github.raw" | bash
```

Releases notarize with the App Store Connect Team API key in `~/.config/apple-notary/config`. Installing needs the GitHub CLI signed in (`gh auth login`).

## License

AGPL-3.0-or-later. See [LICENSE](LICENSE). `scripts/verify-signature.sh` is derived from [Tinycast](https://github.com/okbytes/tinycast), Copyright (C) 2026 Abue Ammar, modified 2026-12-31.
