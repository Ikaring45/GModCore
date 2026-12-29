## Quick comes to the URL package

This release brings the precompiled Quick game library to **GModApp**. The package now builds three small Swift files plus generated resource accessors, down from 345 game files. All six game modules use the same optimized arm64 code as Quick 0.2.5. The URL package retains its maps, fonts, Lua and other client data. It has no binary targets and needs no separate framework import.

**Already using the URL package?** Update **GModCore** to **0.2.6** and keep **GModApp** selected. If your view already calls `GModMainView()`, press **Run**. The package now includes the precompiled Quick runtime. No separate library download or file import is needed.

### Add the package to a new App

1. Tap **+ → Swift Package** and paste this URL.

~~~text
https://github.com/Ikaring45/GModCore
~~~

2. Select **0.2.6** and add **GModApp**. Keep `MyApp.swift` unchanged.
3. Replace the entire default `ContentView.swift` with the following code. Keep only one copy of the view.

```swift
import SwiftUI
import GModApp

struct ContentView: View {
    var body: some View { GModMainView() }
}
```

4. Tap **Run**. At **Choose ZIP from Files**, select your existing **Playable** or **CompleteBase** game content ZIP. Keep it compressed. The content pack comes from your own installation.

[Download ContentView.swift](https://github.com/Ikaring45/GModCore/releases/download/0.2.6/ContentView.swift) · [Apple’s package instructions](https://developer.apple.com/documentation/swift-playgrounds/add-a-swift-package)

### Start with the view already installed

[Download the 0.2.6 URL starter](https://github.com/Ikaring45/GModCore/releases/download/0.2.6/GarrysPAD-0.2.6-Playgrounds.swiftpm.zip). Save it under **On My iPad**, tap the ZIP once in Files and open the extracted `.swiftpm` in Swift Playgrounds. It already has the package, app and view. Keep your original project and saves.

### What to expect on the first run

Git still downloads the repository and Playgrounds must copy resources and link the app. The package compiles three small Swift files plus generated resource accessors. The six game modules are precompiled. The first download may take longer than a later build. The Apple SDK and simulator checks do not measure build time or memory in the iPad editor.

| Symptom | What to try |
| --- | --- |
| `PACKAGE-TARGET:PADRuntime` or `Could not decode ContextModel parameter` | Confirm the resolved version is **0.2.6**. If the old reference is stuck, remove only the package and add it again. |
| `Quick.o` missing or `GarrysPADQuickRoot` undefined | The editor may handle library search paths differently. Try the standalone [0.2.5 Quick app](https://github.com/Ikaring45/GModCore/releases/download/0.2.5/GarrysPAD-0.2.5-Quick.swiftpm.zip) or the [source-only 0.2.5 Compact app](https://github.com/Ikaring45/GModCore/releases/download/0.2.5/GarrysPAD-0.2.5-Compact.swiftpm.zip). Open either as its own document. |
| `No such module 'GModApp'` | Select **GModApp** in the package’s products. |
| Run stops or the editor closes | Record the first error, iPad model, iPadOS and Playgrounds versions. A simulator test cannot establish how the editor links on your device. |

### Validation

The device check resolves the public Git URL in an independent app and builds for arm64 iOS. The simulator check selects the matching arm64 simulator archive in a copy of the same revision. Swift Playgrounds on physical iPad hardware remains unverified. This package targets device builds by default.

[Source and build guide](https://github.com/Ikaring45/GModCore/blob/0.2.6/Tools/ReadyURL/README.md) · [Checksums](https://github.com/Ikaring45/GModCore/releases/download/0.2.6/SHA256SUMS.txt)
