# GModCore 0.2.5 · Faster first build on iPad

If the editor opens but **Run** takes too long or Playgrounds closes, start with **Quick**. The small URL starter downloads and compiles 345 game source files on the iPad. Quick links a precompiled copy of the same game and builds only two Swift files.

| iPadOS 26 app | What happens when you press Run |
| --- | --- |
| [**Quick**](https://github.com/Ikaring45/GModCore/releases/download/0.2.5/GarrysPAD-0.2.5-Quick.swiftpm.zip) | One app target links the included arm64 library. No Git download. Try this first. |
| [**Compact**](https://github.com/Ikaring45/GModCore/releases/download/0.2.5/GarrysPAD-0.2.5-Compact.swiftpm.zip) | Compiles all six Swift modules with fewer concurrent compiler jobs. Works offline. Choose this if the local library cannot be linked. |
| [**URL starter**](https://github.com/Ikaring45/GModCore/releases/download/0.2.5/GarrysPAD-0.2.5-Playgrounds.swiftpm.zip) | Downloads the package from GitHub. Choose this for Swift package updates. The first build still needs substantial time and memory. |

### Open a downloaded app

1. In Files, save **one app ZIP** to **On My iPad**. Tap it once and wait for extraction to finish. Keep your old app and any saves.
2. Open the extracted `.swiftpm` document in Swift Playgrounds. For Quick, look for **GarrysPAD-Quick**. Tap **Run**. All three documents already include the view. Do not add another package or replace any files.
3. At **Choose ZIP from Files**, select the same **Playable** or **CompleteBase** game content ZIP you used before. Keep it compressed and outside the app. Quick and Compact load both map BSPs from this ZIP. Their navigation meshes, fonts, Lua files and visual resources are included.

Quick uses local static linking. If you see `library 'GarrysPAD' not found`, an unsupported linker setting, or an undefined `GarrysPADQuickRoot` symbol, open **Compact** as a separate app. The SDK builds and iPad Simulator tests cannot confirm the behavior of the Swift Playgrounds editor on a physical iPad.

### Use the package in your own App

~~~text
https://github.com/Ikaring45/GModCore
~~~

In an existing URL project, update **GModCore** to **0.2.5** and select **GModApp**. The public package remains Swift-only. Updating an existing URL project still compiles the full game. To use the precompiled game, open the **Quick** document instead.

For a new App, tap **+ → Swift Package**, paste the URL, select **0.2.5** and enable **GModApp**. Keep `MyApp.swift`. Replace the entire default `ContentView.swift` with the following code. If the existing view already matches it, keep that file.

```swift
import SwiftUI
import GModApp

struct ContentView: View {
    var body: some View { GModMainView() }
}
```

[Download ContentView.swift](https://github.com/Ikaring45/GModCore/releases/download/0.2.5/ContentView.swift) · [Apple’s package instructions](https://developer.apple.com/documentation/swift-playgrounds/add-a-swift-package)

## Changes

- Quick includes the optimized arm64 game as a static library. Its app has one Swift target and no external dependencies or binary targets.
- Quick and Compact read the two maps from the required game content ZIP, avoiding an extra 84 MB in the app document.
- The iPad apps and the URL package read 2,162 client files from a single indexed resource. The files retain the original contents and case. The renderer, physics and game logic are shared across editions.

[Setup and troubleshooting](https://github.com/Ikaring45/GModCore/blob/0.2.5/README.md) · [Previous version](https://github.com/Ikaring45/GModCore/releases/tag/0.2.4)
