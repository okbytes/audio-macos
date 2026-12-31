# Audio (macOS)

Audio plays files in place from any folder you choose—such as an iCloud Drive folder synced with `audio-ios`, a Google Drive folder, or a local directory. Each top-level subfolder appears under Folders in the sidebar, and Audio never copies or imports your files.

## Build and Run

Install Xcode with the macOS 27 SDK and XcodeGen (`brew install xcodegen`). Copy `Local.xcconfig.example` to `Local.xcconfig` and set your Apple Developer Team ID.

- Run all checks (strict formatting, static architecture lints, warning-free build, and unit tests):

  ```sh
  scripts/check.sh
  ```

- Build and launch the Debug app (`Audio Dev`):

  ```sh
  scripts/run.sh
  ```
