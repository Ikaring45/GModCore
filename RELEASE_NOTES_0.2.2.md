# GModCore 0.2.2 · Ready via Swift Package

Use the same public package URL in Swift Playgrounds on iPad.

```text
https://github.com/Ikaring45/GModCore
```

## Existing Garry’s PAD app playground

1. Update the existing GModCore package to **0.2.2**. If the package is missing, use **+ → Swift Package**, enter the URL, choose **0.2.2**, and enable **GModApp**.
2. If your view already imports `GModApp` and calls `GModMainView()`, tap **Run**. The package brings its own Ready library. No manual framework download or separate Ready ZIP is needed.
3. When prompted, choose your existing game content ZIP in Files. Leave it compressed. The package does not contain your personal content pack or saves.

Use a URL-based project for this update. The standalone Ready and Compact apps from 0.2.1 already embed a runtime. Keep those projects separately.

## Starting from a blank app

Adding a package leaves the app’s initial view in place. Keep `MyApp.swift` and replace the default `ContentView.swift` once.

```swift
import SwiftUI
import GModApp

struct ContentView: View {
    var body: some View {
        GModMainView()
    }
}
```

The attached **ContentView.swift** contains the same code. An optional **GarrysPAD-0.2.2-Playgrounds.swiftpm.zip** for iPadOS 26 includes the host view and pinned URL. Extract that small starter once in Files and open **Garry's PAD.swiftpm**. Use only one setup method.

## What changed

- Added the precompiled arm64 runtime to the Git package for iPadOS and Apple silicon iPad Simulator. SwiftPM builds just three hand-written package files plus generated resource accessors and the host app.
- Included both libraries in the repository. There is no second URL for a binary download. The first Git fetch and copying the game resources can still take time.
- Protected both navigation meshes from Xcode’s executable stripping step. Their original bytes are verified when loaded.
- Kept the Swift sources for development, tests and future rebuilds. This update focuses on packaging and build load. Game features and content requirements remain as in 0.2.1.

## Testing and limits

The automated checks use the public Git URL, an iPadOS arm64 build and an iPad Simulator launch. The simulator checks resource access, fonts, the content picker and four Settings tabs. These checks do not establish binary target support, memory use or gameplay on a physical iPad running Swift Playgrounds.

[Apple’s package guide](https://developer.apple.com/documentation/swift-playgrounds/add-a-swift-package) · [Setup and known limitations](https://github.com/Ikaring45/GModCore/blob/0.2.2/README.md) · [0.2.1 standalone alternatives](https://github.com/Ikaring45/GModCore/releases/tag/0.2.1)
