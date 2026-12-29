# Garry's PAD in Swift Playgrounds

## Swift Playgrounds on iPad · [0.2.5](https://github.com/Ikaring45/GModCore/releases/tag/0.2.5)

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

### If setup stops

| Symptom | What to try |
| --- | --- |
| Swift logo before the editor opens | Wait for the download and extraction to finish, then open the document under **On My iPad**. |
| The editor opens but Run takes too long or exits | Open **Quick** from the link above. A smaller URL starter still builds the full game locally. |
| `PACKAGE-TARGET:PADRuntime` or `Could not decode ContextModel parameter` | The URL project may still be pinned to an older version. Remove only the old package reference and add **0.2.5**. |
| Git repeatedly fails to fetch | Open **Quick** or **Compact**. Both include their dependencies. |
| `No such module 'GModApp'` | In a URL project, verify the selected product. For Quick, restore its original view from the app ZIP. |
| A duplicate `ContentView` error | Keep one view and one `@main` app. |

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
