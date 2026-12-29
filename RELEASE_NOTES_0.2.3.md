# GModCore 0.2.3 · Playgrounds package fix and faster asset loading

## Add or update the package

```text
https://github.com/Ikaring45/GModCore
```

1. In Swift Playgrounds, add the URL using **+ → Swift Package**, select **0.2.3** and enable **GModApp**. If the package is already present, update that dependency.
2. The **0.2.2 starter** has an upper bound below 0.2.3. Change its version rule, or remove only the GModCore dependency and add it again. Keep your project, Swift files and game content.
3. If the app already uses `GModMainView()`, tap **Run**. For a new app, replace all the text in **ContentView.swift** with the code below. Leave **MyApp.swift** in place.

```swift
import SwiftUI
import GModApp

struct ContentView: View {
    var body: some View { GModMainView() }
}
```

4. At **Choose ZIP from Files**, select the existing compressed game content pack.

## Fixes

- Removed the environment lookup that triggered `Could not decode ContextModel parameter` at line 176 of the 0.2.2 manifest. Package evaluation no longer scans directories or requests a SwiftPM context. The package still contains the precompiled Ready runtime.
- The new starter resolves to 0.2.3 and permits later 0.2.x updates. Xcode and Playgrounds projects use version 0.2.3, build 203.
- Corrected Source VTF offsets for embedded data slices and reduced copies and temporary allocations when decoding textures. Added tests for animated mip levels, short buffers, transparency and block alpha.
- Reused the mounted VPK indexes when a fresh check of the ZIP directory matches. The game still loads selected add-ons separately for each session.
- Replaced repeated folder walks with case-insensitive lookups against the validated client manifest. Cache verified bundled navigation meshes with an 8 MiB cost limit and restore missing or changed temporary files.
- Source builds now use the same stored navigation data as Ready, avoiding accidental executable stripping in Release builds.

## Optional downloads for iPadOS 26

- **Playgrounds.swiftpm.zip** includes the host view and URL dependency.
- **Compact.swiftpm.zip** builds the Swift modules locally. Use it if package resolution or binary loading fails. This path has a larger first build.
- **ContentView.swift** contains the exact snippet above. **SHA256SUMS.txt** lists all three files.

Extract only the chosen app archive and open the resulting `.swiftpm` document. Leave the separate game content ZIP compressed. Do not add GModCore to the standalone Compact project.

## Validation

Automated checks cover a context-free manifest launch, the public Git dependency, arm64 SDK builds, iPad Simulator startup, the content picker, Settings tabs, resource integrity and source regression tests. The simulator and desktop tests cannot determine real Playgrounds memory use, package support or frame rate on your iPad.

[Setup and troubleshooting](https://github.com/Ikaring45/GModCore/blob/0.2.3/README.md) · [Apple’s package guide](https://developer.apple.com/documentation/swift-playgrounds/add-a-swift-package) · [Earlier releases](https://github.com/Ikaring45/GModCore/releases)
