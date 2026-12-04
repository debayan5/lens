# Lens (native iPhone camera), version 1.12.0

## Files (all in the repo root)
- `LensApp.swift`, `ContentView.swift`, `CameraModel.swift`: the app
- `Support.swift`: haptics, saving into the Lens album, share sheet
- `SettingsView.swift`: Settings screen
- `Gallery.swift`: in-app gallery
- `make_icon.swift`: draws the app icon during the build
- `project.yml`: XcodeGen project definition (version number lives here)
- `changelog.json`: shown in the What's new popup and linked from it
- `.github/workflows/build.yml`: builds the IPA (manual trigger only)

## Build
Actions tab -> "Build IPA" -> Run workflow. The IPA is attached to a GitHub Release
and listed in `source.json` for Feather / ESign.

## Local build (Mac)
`swift make_icon.swift && brew install xcodegen && xcodegen generate && open Lens.xcodeproj`

## Notes
- The workflow downloads the Real-ESRGAN x4plus Core ML model (BSD-3-Clause) during the build.
  If that step fails, the app still builds and falls back to Apple's super-resolution model.
- Generated during the build and not committed: `Assets.xcassets/`, `Models/`, `Lens.xcodeproj/`.
