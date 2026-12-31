# Audio (macOS)

`Audio.xcodeproj` is generated from `project.yml`. The install and release scripts match What's Next and Key Overrides; keep them in step.

## Commands

- Verify changes: `./scripts/check.sh`
- Build & install Dev (`/Applications/Audio Dev.app`, `com.okbytes.Audio.dev`): `./scripts/install-dev.sh`
- Clean up Dev when finished: quit it, then delete only `/Applications/Audio Dev.app`.
- Regenerate the Xcode project after adding/removing files or editing `project.yml`: `xcodegen generate`
- Verify a Release signature: `./scripts/verify-signature.sh <path-to-.app>`
- Cut a signed, notarized GitHub release (only when asked): `./scripts/release.sh [version]`
- Install/update from the latest release: `gh api repos/okbytes/audio-macos/contents/scripts/install.sh -H "Accept: application/vnd.github.raw" | bash`
- The same into `~/Applications`, for a Mac where `/Applications` is managed: use `install-user.sh` in that command.
