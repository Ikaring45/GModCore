# GModCore 0.2.4 · Swift-only package for iPad

This release removes the `PADRuntime` binary target that Swift Playgrounds reported missing during the 0.2.3 app build. It keeps the existing game implementation, content packs and public view.

## Update the app

```text
https://github.com/Ikaring45/GModCore
```

1. Update **GModCore** to **0.2.4** in your existing app. If it stays on the previous version or still shows `PACKAGE-TARGET:PADRuntime`, remove only the old package reference, then add the URL again with **+ → Swift Package**. Select **0.2.4** and enable **GModApp**.
2. Keep **MyApp.swift**. If the current **ContentView.swift** already imports `GModApp` and displays `GModMainView()`, it needs no changes. For a new app, replace the whole default view with the following code.

```swift
import SwiftUI
import GModApp

struct ContentView: View {
    var body: some View { GModMainView() }
}
```

3. Tap **Run**. When prompted, select the existing compressed game content ZIP from Files.

## What to expect

The URL package now compiles all six Swift libraries on the device. The dependency order reduces overlap between modules, but the first build can take more time and memory. The package uses standard SwiftPM settings and no binary targets, Clang targets or external dependencies on Apple platforms. The 0.2.3 texture decoding and lookup optimizations are retained.

## Optional files for iPadOS 26

- **Playgrounds.swiftpm.zip** includes the URL and the view, ready to build.
- **Compact.swiftpm.zip** contains the Swift sources and resources locally. Try this if the Git fetch fails or Playgrounds runs out of memory. Compact requests fewer compiler jobs. Skip the package-add step in this project.
- **ContentView.swift** matches the snippet above. **SHA256SUMS.txt** covers all three files.

Extract just the chosen app archive in Files. Open the resulting `.swiftpm` document and leave the game content ZIP compressed.

The automated checks exercise the Git dependency in a separate Xcode project, the iPadOS arm64 SDK build, the iPad Simulator launch, the content picker and Settings. A physical iPad running Swift Playgrounds is still needed to confirm build memory and gameplay.

[Setup and troubleshooting](https://github.com/Ikaring45/GModCore/blob/0.2.4/README.md) · [Earlier releases](https://github.com/Ikaring45/GModCore/releases)
