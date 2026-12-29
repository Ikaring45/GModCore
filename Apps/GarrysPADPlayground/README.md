# Garry's PAD in Swift Playgrounds

## Swift Playgrounds on iPad · [0.2.3](https://github.com/Ikaring45/GModCore/releases/tag/0.2.3)

Use **GModApp** from the public Swift package. Ready includes the precompiled arm64 runtime. You can skip the separate framework and app downloads.

```text
https://github.com/Ikaring45/GModCore
```

### Update an existing project

1. Open your existing URL-based app playground. Select **GModCore** under Packages and choose **0.2.3**. Enable the **GModApp** product.
2. The **0.2.2 starter** accepts only versions below 0.2.3. If the new version is unavailable, change the version rule. If you cannot edit it, remove only the GModCore package reference and add it again using the steps below. Keep the app, Swift files, saves and game ZIP.
3. If your view already imports `GModApp` and displays `GModMainView()`, tap **Run**. You can keep your existing view and app icon.

### Set up a new app or replace ContentView.swift

1. In Swift Playgrounds, create an **App**. Tap **+ → Swift Package**, paste the URL above and press Return. Choose **0.2.3**, enable **GModApp**, then tap **Add to Project**. Add the package only once.
2. Open **ContentView.swift** in the code sidebar. Select all the existing text, including the example view, and replace it with the complete block below. Keep **MyApp.swift** unchanged. It already opens `ContentView()` inside `WindowGroup`.

```swift
import SwiftUI
import GModApp

struct ContentView: View {
    var body: some View { GModMainView() }
}
```

3. Tap **Run**. At **Choose ZIP from Files**, select your own game content ZIP. Keep this ZIP compressed in Files or iCloud Drive. Leave it outside the app’s Resources. Existing Playable or CompleteBase packs can be reused.

[Download ContentView.swift](https://github.com/Ikaring45/GModCore/releases/download/0.2.3/ContentView.swift) · [Apple’s package instructions](https://developer.apple.com/documentation/swift-playgrounds/add-a-swift-package)

### If setup stops

| What you see | What to do |
| --- | --- |
| `Could not decode ContextModel parameter` or a crash at `Package.swift:176` | Check that the selected version is **0.2.3**. The 0.2.2 manifest failed while reading the package context on iPad. Version 0.2.3 uses a static package definition. |
| `not valid git repository` followed by repeated failures | Keep the original project. Try the URL in a fresh App with 0.2.3, or use the offline Compact project below. |
| `No such module 'GModApp'` | Check that package resolution finished and **GModApp** is enabled. |
| The default SwiftUI screen or a duplicate `ContentView` error | Replace the full contents of the original file. Keep a single `struct ContentView` and a single `@main` app. |

### Optional iPadOS 26 projects

- [URL starter](https://github.com/Ikaring45/GModCore/releases/download/0.2.3/GarrysPAD-0.2.3-Playgrounds.swiftpm.zip) includes the view and package reference. It opens at 0.2.3 and allows later 0.2.x updates.
- [Compact source app](https://github.com/Ikaring45/GModCore/releases/download/0.2.3/GarrysPAD-0.2.3-Compact.swiftpm.zip) includes all six Swift modules. It needs no Git fetch or binary target. Compiling locally takes more time and memory.

Extract **one app archive** in Files, then open its `.swiftpm` document. Keep the game content ZIP compressed. Standalone Ready and Compact apps already contain the runtime, so skip the package-add step in those apps.

The URL version compiles three handwritten package files plus generated resource accessors and your host app. The first download and resource copy can still take time. We check the iOS build and simulator separately. Physical iPad performance and compatibility with the installed Swift Playgrounds version still need device testing.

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
