<h1 align="center">Lens</h1>

<p align="center"><i>A camera app made the way a camera should be: your hands on every setting,<br>and a few tricks the stock app never learned.</i></p>

```
        .-""""""-.
      .'  .----.  '.
     /   /  ()  \   \         Native iPhone camera
    |   |   __   |   |        Swift + SwiftUI + AVFoundation
     \   \  \/  /   /         Built on GitHub Actions, sideloaded with Feather / ESign
      '.  '----'  .'
        '-......-'
```

## What it does

| Mode | The idea |
|---|---|
| **PHOTO** | Lossless PNG, RAW (DNG), or Apple's own processing. HDR bracket merge, self-timer, flash, steady-shutter, 60 fps viewfinder, hold the shutter for a best-shot burst |
| **PORTRAIT** | Real depth from the camera. Background blur added at capture, strength is yours to set |
| **LOW LIGHT** | Handheld: 8 aligned frames stacked. On a tripod: up to 128 long frames, astro style, with optional star trails |
| **VIDEO** | 4K at 30 or 60 fps, stabilization you choose, flashlight that lights only while recording, optional enhancer |
| **:: More modes** | The round button at the left of the mode bar. Long exposure lives here, and more modes are on the way |

**Zoom to 15x that actually tries.** From 5x the shutter becomes a steady burst: wait for a still phone, drop blurry frames, align, merge, then upscale with **Real-ESRGAN x4plus** running on the Neural Engine.

Also inside: exposure slider and AE/AF lock, face and eye focus, dark-scene hint, in-app gallery with info and share, a What's new screen and a full changelog viewer (Settings > About > Version), volume buttons as shutter, and photo metadata (plus optional location).

## Under the hood

- Photos are processed as 16-bit stacks so long averages keep their detail.
- Tripod detection reads the gyroscope's peak motion, not a single noisy sample.
- The whole thing builds from text files: `project.yml` (XcodeGen) + a GitHub Actions workflow. No Xcode project is stored.
- A **sanity check** (`scripts/sanity_check.py`) runs before every build. It catches leftover replacement markers, broken braces, a missing shutter button, files not listed in `project.yml`, and a changelog that does not match the version. It fails in seconds, not after a ten-minute Mac build.
- Every GitHub release carries the changelog for its version as the release notes.

## Build it

1. Push this folder to a GitHub repo (the workflow lives in `.github/workflows/build.yml`).
2. **Actions** tab, **Build IPA**, **Run workflow**. Builds only happen when you ask.
3. The IPA is attached to a Release and listed in `source.json`. Add that source in Feather / ESign, download, sign, enjoy.

The first build downloads the Real-ESRGAN model once and stores it in `ml-model/`; every build after that reuses the stored copy.

Local (Mac): `swift make_icon.swift && brew install xcodegen && xcodegen generate && open Lens.xcodeproj`

## Files

```
LensApp.swift        app entry
ContentView.swift    the interface
CameraModel.swift    camera, burst, stacking, zoom, video
Support.swift        haptics, Photos album, share, location, theme, changelog loader
SettingsView.swift   settings and the changelog viewer
Gallery.swift        in-app gallery
make_icon.swift      draws the app icon during the build
project.yml          project definition and version
changelog.json       what's new
scripts/             sanity_check.py
.github/workflows/   build.yml
build.yml            same workflow, visible copy for phones that hide dot-folders
gitignore.txt        same as .gitignore, visible copy
```

## Credits and licences

- **Lens** is made by **Debayan**.
- **Real-ESRGAN** by Xintao Wang et al., BSD 3-Clause, Copyright (c) 2021 Xintao Wang. Core ML conversion shared by ddutchie. The licence and attribution travel with the model in `ml-model/` and inside the app.

Built and tested on an iPhone 13.
