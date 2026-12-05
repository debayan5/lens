# Lens (native iPhone camera), version 1.12.1

## Files (all in the repo root)
- `LensApp.swift`, `ContentView.swift`, `CameraModel.swift`: the app
- `Support.swift`: haptics, saving into the Lens album, share sheet
- `SettingsView.swift`: Settings screen
- `Gallery.swift`: in-app gallery
- `make_icon.swift`: draws the app icon during the build
- `project.yml`: XcodeGen project definition (version number lives here)
- `changelog.json`: shown in the What's new popup and linked from it
- `.github/workflows/build.yml`: builds the IPA (manual trigger only)

Copies for phones that hide dot-files: `build-workflow.yml` is the same as
`.github/workflows/build.yml`, and `gitignore.txt` is the same as `.gitignore`.
You can delete both copies after you have used them.

## Build
Actions tab -> "Build IPA" -> Run workflow. The IPA is attached to a GitHub Release
and listed in `source.json` for Feather / ESign.

## Local build (Mac)
`swift make_icon.swift && brew install xcodegen && xcodegen generate && open Lens.xcodeproj`
