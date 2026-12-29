# Garry's PAD in Swift Playgrounds

## Swift Playgrounds on iPad · [0.2.6](https://github.com/Ikaring45/GModCore/releases/tag/0.2.6)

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

## Playing the game

After selection the app reads the ZIP64 directory without copying or extracting
the archive,
shows GMod's original HTML/CSS/JS home, then presents `gm_construct` and
`gm_flatgrass`. Selecting a world shows the original GMod loading document,
reads that BSP directly from the ZIP, resolves its VMT/VTF materials from the
nested VPKs, and starts the paired Sandbox SERVER/CLIENT session. Home UI
sounds also come from the nested GMod VPK. The on-screen left joystick moves,
the right pad looks, **JUMP** jumps, **Q** opens the live Sandbox Spawnmenu,
**C** requests the context-menu lifecycle, and Pause retains the current map
and view for Resume Game. These are the intended controls, not a claim of
stable device behavior: Q/C delay/reopening, glyph orientation, sound replay
and other outstanding issues are listed in the [root README](../../README.md).

If the ZIP cannot be opened, the app reports the error and lets you choose a different pack.

## Creating the ZIP on the Windows PC

Run `Tools/ContentPack/New-GarrysPADContentPack.ps1` from the repository, then
copy its output to Files/iCloud Drive. Select it from Garry's PAD on first
launch. The recommended filename is:

`GarrysPAD_Content_Playable.zip`

Use the packer's default `Playable` profile. The currently verified stock pack
is about 4.88 GB. The smaller `Playground` profile remains useful only for ZIP
transfer and home/BSP diagnostics; it deliberately omits the VPK families and
therefore cannot provide the real world textures or UI sounds.

The direct reader mounts the Files/iCloud Drive ZIP64 directory in place. Maps
and HTML are read
as stored ZIP entries, while nested VPK directory/chunk files are read by exact
byte range; the iPad does not create a second multi-gigabyte extracted copy.
The audited Lua/VGUI/font startup closure is still supplied by `GModApp`.
