# Garry's PAD in Swift Playgrounds

## Swift Playgrounds on iPad · [0.2.4](https://github.com/Ikaring45/GModCore/releases/tag/0.2.4)

[**Download Compact**](https://github.com/Ikaring45/GModCore/releases/download/0.2.4/GarrysPAD-0.2.4-Compact.swiftpm.zip) · [**Download the small URL starter**](https://github.com/Ikaring45/GModCore/releases/download/0.2.4/GarrysPAD-0.2.4-Playgrounds.swiftpm.zip)

On iPadOS 26, save one app ZIP to **On My iPad** in Files. Tap it once to extract it, wait for extraction to finish, then open the resulting **.swiftpm** document in Swift Playgrounds. Compact works without a Git fetch. The smaller starter is easier to open when Playgrounds stalls before showing the editor. Both include the view. Skip the package setup steps below when using these documents. Keep the separate game content ZIP compressed.

Use **GModApp** from the Swift package below. Version **0.2.4** builds the six runtime libraries from Swift source. It removes the binary target behind the reported `PACKAGE-TARGET:PADRuntime` build error.

```text
https://github.com/Ikaring45/GModCore
```

[Open an existing .swiftpm document](#app-documents-for-ipados-26) · [Troubleshooting](#if-setup-stops)

### Update an existing project

1. Open your existing URL-based app playground. Update **GModCore** to **0.2.4** and enable **GModApp**.
2. If the package stays at 0.2.2 or 0.2.3, check the version rule. The 0.2.2 starter only allows versions below 0.2.3. If you cannot change the rule or the old target still appears, remove **only the GModCore package reference** and add the URL again. Keep your project, Swift files, saves and game content.
3. If your view already imports `GModApp` and displays `GModMainView()`, leave it in place and tap **Run**.

### Set up a new app or replace ContentView.swift

1. Create an **App** in Swift Playgrounds. Tap **+ → Swift Package**, paste the URL above and press Return. Choose **0.2.4**, enable **GModApp**, then tap **Add to Project**.
2. Open **ContentView.swift** in the code sidebar. Select all text, including the sample view, and replace it with this complete block. Keep **MyApp.swift** unchanged. It already opens `ContentView()` inside `WindowGroup`.

```swift
import SwiftUI
import GModApp

struct ContentView: View {
    var body: some View { GModMainView() }
}
```

3. Tap **Run**. The first build compiles the game on your iPad. It can take longer and use more memory than the earlier precompiled package.
4. At **Choose ZIP from Files**, select your existing game content ZIP. Keep this ZIP compressed in Files or iCloud Drive and outside the app’s Resources. Playable and CompleteBase packs can be reused.

[Download ContentView.swift](https://github.com/Ikaring45/GModCore/releases/download/0.2.4/ContentView.swift) · [Apple’s package instructions](https://developer.apple.com/documentation/swift-playgrounds/add-a-swift-package)

### If setup stops

| What you see | What to do |
| --- | --- |
| `Unable to resolve build file` with `PACKAGE-TARGET:PADRuntime` | Check the resolved version. **0.2.4** contains no such target. If the old reference persists, use the update steps above or open the new starter in a fresh folder. |
| `Could not decode ContextModel parameter` | Select **0.2.4**. The package definition reads no environment variables. |
| `not valid git repository` followed by repeated failures | Keep the original app and use the offline Compact project below. |
| The first build takes too long or Playgrounds closes | Try Compact. It requests fewer compiler jobs, but still compiles the full game on your device. |
| `No such module 'GModApp'` | Confirm the package has finished resolving and the **GModApp** product is enabled. |
| A duplicate `ContentView` error | Keep one `struct ContentView` and one `@main` app. Replace the old view in its original file. |

### App documents for iPadOS 26

- [GarrysPAD-Compact.swiftpm](https://github.com/Ikaring45/GModCore/tree/main/Playgrounds/0.2.4/GarrysPAD-Compact.swiftpm) includes the six Swift libraries and their resources. It requests fewer compiler jobs, works without a Git fetch and has no external dependencies. **Do not add GModCore to this document.**
- [GarrysPAD-URL.swiftpm](https://github.com/Ikaring45/GModCore/tree/main/Playgrounds/0.2.4/GarrysPAD-URL.swiftpm) is the smaller starter. It uses the iPad app template with the view and package reference included. Its lock file selects 0.2.4 and allows updates within 0.2.x.

These links show the **unpacked folders** on GitHub. To open one from an existing checkout or a synced drive, copy the complete `.swiftpm` document to **On My iPad** in Files. Keep its hidden `.swiftpm/playgrounds` folder. Open the document in Swift Playgrounds and tap **Run**. For Safari, use an app download at the top of this page.

If **Garry’s PAD Local** stays on the Swift logo before the editor appears, let the entire document finish downloading first. The new Compact document includes the iPad workspace and a manifest cache rebuilt for the local targets. It contains about 2,600 files. If it still stalls, keep the original and try the small URL starter or a new App with the package URL. The first build still compiles the full game. Keep the separate game content ZIP compressed.

The SDK build and iPad Simulator checks cannot establish performance or compatibility on a physical iPad running Swift Playgrounds.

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
