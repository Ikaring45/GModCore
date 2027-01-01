## Swift Playgrounds link fix

This update fixes the four unresolved SwiftUI `_TaskModifier2` symbols reported in Quick. Both editions use the same rebuilt game runtime. The Derma menu keeps its 30 Hz refresh while visible. The Quick build also disables automatic linking of UIUtilities, CoreAudioTypes and SwiftUICore.

The device libraries passed the iPadOS build and link checks on GitHub Actions. Physical iPad behavior and the warnings in the Playgrounds editor still need verification. This update focuses on startup. The current Sandbox compatibility limits are listed in the [guide](https://github.com/Ikaring45/GModCore/blob/0.2.8/README.md).

## Swift Playgrounds on iPad · [0.2.8](https://github.com/Ikaring45/GModCore/releases/tag/0.2.8)

**Upgrading an existing project?** Update GModCore to **0.2.8**, select **GModApp** and keep the existing `GModMainView()` call. Quick and the URL package use the same precompiled game library.

| Download for iPad | When to choose it |
| --- | --- |
| [Quick](https://github.com/Ikaring45/GModCore/releases/download/0.2.8/GarrysPAD-0.2.8-Quick.swiftpm.zip) | Open a standalone document with the library included. No package download is needed. |
| [URL starter](https://github.com/Ikaring45/GModCore/releases/download/0.2.8/GarrysPAD-0.2.8-Playgrounds.swiftpm.zip) | Open a small project linked to this release. Connect to GitHub on the first run. |

Both documents target iPadOS 26 or later and need the content ZIP from your own installation. Keep your previous document and saves until you have tested this release.

### Open a downloaded project

1. Save one project ZIP under **On My iPad**. In Files, tap the ZIP once to extract it. Keep the previous document and saves until you have tested the new one.
2. Open the extracted `.swiftpm` in Swift Playgrounds. Quick includes a local library and two Swift files. The URL starter fetches GModCore on first use.
3. Tap **Run** and choose the **Playable** or **CompleteBase** content ZIP. Leave that ZIP compressed. Quick already has its own view. Adding the URL package or replacing its view would mix the two setups.

### Add the URL package to a new App

1. Tap **+ → Swift Package** and paste this URL.

~~~text
https://github.com/Ikaring45/GModCore
~~~

2. Select **0.2.8** and add **GModApp**. Keep `MyApp.swift` unchanged.
3. Replace the entire default `ContentView.swift` with the following code. Keep only one copy of the view.

```swift
import SwiftUI
import GModApp

struct ContentView: View {
    var body: some View { GModMainView() }
}
```

4. Tap **Run**. At **Choose ZIP from Files**, select your existing **Playable** or **CompleteBase** game content ZIP. Keep it compressed. The content pack comes from your own installation.

[ContentView.swift](https://github.com/Ikaring45/GModCore/blob/0.2.8/Apps/GarrysPADPlayground/ContentView.swift) · [Apple’s package instructions](https://developer.apple.com/documentation/swift-playgrounds/add-a-swift-package)

### What to expect on the first run

For a URL project, Git downloads the repository and Playgrounds must copy resources and link the app. The package compiles three small Swift files plus generated resource accessors. The six game modules are precompiled. The first download may take longer than a later build. The Apple SDK and simulator checks do not measure build time or memory in the iPad editor.

| Symptom | What to try |
| --- | --- |
| `PACKAGE-TARGET:PADRuntime` or `Could not decode ContextModel parameter` | Confirm the resolved commit matches the intended project. If the old reference is stuck, remove only the package and add it again. |
| `Quick.o` missing or `GarrysPADQuickRoot` undefined | The editor may handle library search paths differently. Try the standalone Quick document or the older [source-only 0.2.5 Compact app](https://github.com/Ikaring45/GModCore/releases/download/0.2.5/GarrysPAD-0.2.5-Compact.swiftpm.zip). Open either as its own document. |
| `No such module 'GModApp'` | Select **GModApp** in the package’s products. |
| Run stops or the editor closes | Record the first error, iPad model, iPadOS and Playgrounds versions. A simulator test cannot establish how the editor links on your device. |
