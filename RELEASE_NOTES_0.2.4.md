# GModCore 0.2.4 · Swift-only package for iPad

This release removes the `PADRuntime` binary target that Swift Playgrounds reported missing during the 0.2.3 app build. It keeps the existing game implementation, content packs and public view.

[**Download Compact**](https://github.com/Ikaring45/GModCore/releases/download/0.2.4/GarrysPAD-0.2.4-Compact.swiftpm.zip) · [**Download the small URL starter**](https://github.com/Ikaring45/GModCore/releases/download/0.2.4/GarrysPAD-0.2.4-Playgrounds.swiftpm.zip)

On iPadOS 26, save one app ZIP to **On My iPad** in Files. Tap it once to extract it, wait for extraction to finish, then open the resulting **.swiftpm** document in Swift Playgrounds. Compact works without a Git fetch. The smaller starter is easier to open when Playgrounds stalls before showing the editor. Both include the view. Skip the package setup steps below when using these documents. Keep the separate game content ZIP compressed.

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

## App documents for iPadOS 26

- [GarrysPAD-Compact.swiftpm](https://github.com/Ikaring45/GModCore/tree/main/Playgrounds/0.2.4/GarrysPAD-Compact.swiftpm) includes the six Swift libraries and their resources. It requests fewer compiler jobs, works without a Git fetch and has no external dependencies. **Do not add GModCore to this document.**
- [GarrysPAD-URL.swiftpm](https://github.com/Ikaring45/GModCore/tree/main/Playgrounds/0.2.4/GarrysPAD-URL.swiftpm) is the smaller starter. It uses the iPad app template with the view and package reference included. Its lock file selects 0.2.4 and allows updates within 0.2.x.

These links show the **unpacked folders** on GitHub. To open one from an existing checkout or a synced drive, copy the complete `.swiftpm` document to **On My iPad** in Files. Keep its hidden `.swiftpm/playgrounds` folder. Open the document in Swift Playgrounds and tap **Run**. For Safari, use an app download at the top of this page.

If **Garry’s PAD Local** stays on the Swift logo before the editor appears, let the entire document finish downloading first. The new Compact document includes the iPad workspace and a manifest cache rebuilt for the local targets. It contains about 2,600 files. If it still stalls, keep the original and try the small URL starter or a new App with the package URL. The first build still compiles the full game. Keep the separate game content ZIP compressed.

**ContentView.swift** matches the code above. **SHA256SUMS.txt** covers both app downloads, that file and the unpacked project folders in the repository.

The automated checks exercise the Git dependency in a separate Xcode project, the iPadOS arm64 SDK build, the iPad Simulator launch, the content picker and Settings. A physical iPad running Swift Playgrounds is still needed to confirm build memory and gameplay.

[Setup and troubleshooting](https://github.com/Ikaring45/GModCore/blob/0.2.4/README.md) · [Earlier releases](https://github.com/Ikaring45/GModCore/releases)
