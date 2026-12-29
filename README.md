# Garry's PAD / GModCore

Garry's PAD is an experimental Swift and Metal runtime for playing Sandbox on iPad with Lua scripts and assets from your own Garry's Mod installation. It runs local MENU, CLIENT, and SERVER scripts and reads Source content directly.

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

<p align="center">
  <a href="Docs/Screenshots/loading.jpg"><img src="Docs/Screenshots/loading.jpg" width="32%" alt="Loading gm_construct in Sandbox"></a>
  <a href="Docs/Screenshots/toolgun.jpg"><img src="Docs/Screenshots/toolgun.jpg" width="65.7%" alt="Toolgun with movement and touch controls"></a>
</p>

Screenshots from an earlier iPad build. Select an image to enlarge it.

<details>
<summary>Home, map, pause, and spawn menus</summary>

<p align="center">
  <a href="Docs/Screenshots/home.jpg"><img src="Docs/Screenshots/home.jpg" width="44.7%" alt="Home menu"></a>
  <a href="Docs/Screenshots/corridor.jpg"><img src="Docs/Screenshots/corridor.jpg" width="35.5%" alt="Interior of gm_construct"></a>
  <a href="Docs/Screenshots/pause.jpg"><img src="Docs/Screenshots/pause.jpg" width="16.7%" alt="Pause menu"></a>
</p>

Open **Q** to select a weapon or spawn a vehicle seat.

<p align="center">
  <a href="Docs/Screenshots/weapons.jpg"><img src="Docs/Screenshots/weapons.jpg" width="48.3%" alt="Weapon selection and tool settings"></a>
  <a href="Docs/Screenshots/seats.jpg"><img src="Docs/Screenshots/seats.jpg" width="49.5%" alt="Seats under Vehicles"></a>
</p>

</details>

## Build your content pack on Windows

Download and extract the [0.2.3 source tree](https://github.com/Ikaring45/GModCore/archive/refs/tags/0.2.3.zip). Open PowerShell 7 in its root folder. Replace the paths with your Steam library and destination. Add `-PlanOnly` to preview the files before building.

~~~powershell
pwsh -NoProfile -File .\Tools\ContentPack\New-GarrysPADContentPack.ps1 -GModInstallRoot 'D:\SteamLibrary\steamapps\common\GarrysMod' -OutputPath 'D:\GarrysPAD_Content_Playable.zip' -Profile Playable
pwsh -NoProfile -File .\Tools\ContentPack\Test-GarrysPADContentPack.ps1 -Path 'D:\GarrysPAD_Content_Playable.zip'
~~~

Transfer the ZIP to Files on the iPad. The smaller Playground profile is for diagnostics. It omits VPK files needed for many textures and sounds. Use **Content** on Home to switch packs or verify their contents.

## Play Sandbox

Use the left stick to move and the right pad to aim. **Q** opens the spawn menu. **C** opens the context menu. Pause to resume, disconnect, or open Options.

| Action | Controls |
| --- | --- |
| Spawn a prop | Aim at the floor, open Q, choose a prop and close Q. Models need matching MDL, VVD, VTX and PHY data. Supported props work without a separate physics manifest. |
| Move or freeze | Equip the Physgun and hold FIRE on a prop, vehicle or ragdoll part. Adjust distance or rotation while holding it. Release FIRE to drop, press ALT to freeze, or aim at the frozen object and press RELOAD to release it. |
| Use a vehicle | Choose Vehicles in Q. Approach the vehicle and press USE to enter or leave. |
| Spawn NPCs | Select NPCs in Q. Try three Combine soldiers in an open area to observe firing turns and friendly fire checks. |
| Use a weapon | Select Weapons in Q. FIRE and ALT trigger primary and secondary actions. |
| Build a constraint | Choose the Toolgun mode, aim at the first object and press FIRE, then pick the second object or the ground. For supported tools, RELOAD removes the constraint. UNDO reverses the latest recorded action. |
| Set an axis | FIRE previews placement and a second FIRE places it. Use ALT twice to preserve the current placement. |
| Paint and trails | Set options in Q. Paint with FIRE or ALT, or use RELOAD to clear a prop's decals. Attach a trail with FIRE and remove it with ALT. |
| Take a picture | Select Camera. Hold ALT and drag vertically for zoom or horizontally for roll. RELOAD resets the view. FIRE saves a Metal frame as JPEG under `Documents/screenshots` without the SwiftUI touch controls. |

[Duplication and local saves](https://github.com/Ikaring45/GModCore/blob/0.2.3/Docs/SandboxSaves.md)

### Add-ons and Workshop

Open Add-ons to select local content and enable trusted scripts. Supported inputs include local Workshop folders and GMA archives. Reopen the map after changing the selection.

The importer can fetch public files when Steam supplies a direct download URL. Review the source and items first. Collections are limited to 256 IDs, eight levels and 256 MiB of expanded selections. The OS can evict cached downloads. Some items require Steam client delivery, additional dependencies, or native modules. The optional author repositories for [Wiremod](https://github.com/wiremod/wire) and [PAC3](https://github.com/CapsAdmin/pac3) can differ from their Workshop releases.

## Changes in 0.2.3

- Removed the call that triggered the reported package-add crash in Swift Playgrounds. Package resolution needs no environment lookup or directory scan in `Package.swift`.
- Corrected texture offsets for VTF data read from a slice. Reduced temporary pixel and palette allocations during texture decoding.
- Reuse the mounted VPK indexes when the selected ZIP and its directory entries still match. Add-ons are rebuilt for each session.
- Index bundled assets once and cache verified navigation data with an 8 MiB cost limit. Files from add-ons and Workshop stay outside the bundled index.

[Release notes](https://github.com/Ikaring45/GModCore/releases/tag/0.2.3) · [All releases](https://github.com/Ikaring45/GModCore/releases)

## Compatibility and diagnostics

- This is a local Sandbox runtime. Joining PC servers, Steam authentication and full multiplayer prediction are unavailable.
- GLua, VPhysics, weapons, NPC schedules, vehicle types and Toolgun modes have partial coverage. An add-on may call APIs or depend on binary modules that the runtime does not provide.
- Source material combinations, custom loading HTML, schemes and map-specific effects can differ. The renderer supports Studio materials, lightmaps, displacement layers, signed water normals, projected light, shadows and selected reflection and refraction passes.
- Check Q/C reopening, text orientation, touch response, audio, water and distant scenery on your iPad. Simulator checks do not measure physical-device performance.
- When reporting a problem, include the release, iPad model, OS, project type, map, content profile and steps. Look in the console for `[GarrysPAD]`, `[Session]`, `[Loading]`, `[Startup]`, MENU, CLIENT and SERVER. Share a short diagnostic excerpt with personal paths removed.

## Development

Use the [0.2.3 tag](https://github.com/Ikaring45/GModCore/tree/0.2.3) for the code described here. Apple builds default to Ready. To build from source on a Mac, run `python3 Tools/ReadyURL/manifest.py source` in a development checkout. Switch back with `python3 Tools/ReadyURL/manifest.py ready` before committing. Windows and Linux select the source targets automatically. See the [Ready build and validation instructions](https://github.com/Ikaring45/GModCore/blob/0.2.3/Tools/ReadyURL/README.md).

| Module | Role |
| --- | --- |
| GModApp | SwiftUI host, Home, input, preferences and diagnostics |
| GModMetal | World, Studio model, text and surface rendering |
| GModGameSession | Local server and client sessions, maps and fixed ticks |
| GModGameAssets | Manifest-backed base content |
| GModEngine | Source and GLua APIs, VFS, VGUI, networking and physics |
| GModLua | Swift implementation of a Lua 5.1-compatible VM |

For portable checks, use a Swift toolchain with the platform SDK. Windows builds also need Visual Studio Build Tools.

~~~powershell
swift test --jobs 2 --filter 'GMLuaMenuSessionTests|GMLuaVGUIResourceInstanceTests'
swift build --product GModLuaConformance
swift run GModLuaConformance --eval 'print(table.getn({10, 20, 30}))'
swift run GModLuaConformance --trace-file .\path\to\test.lua
~~~

See the [iPadOS workflow](https://github.com/Ikaring45/GModCore/blob/0.2.3/.github/workflows/validate-ipados.yml), [Xcode host](https://github.com/Ikaring45/GModCore/blob/0.2.3/Apps/GarrysPAD/README.md) and [validation runs](https://github.com/Ikaring45/GModCore/actions). The Xcode host requires a development team and signing for device installation.

[Boot sequence](https://github.com/Ikaring45/GModCore/blob/0.2.3/GMOD_BOOT_SEQUENCE.md) · [GameUI resources](https://github.com/Ikaring45/GModCore/blob/0.2.3/GAMEUI_PARITY_2026-10-16.md) · [VGUI stability](https://github.com/Ikaring45/GModCore/blob/0.2.3/VGUI_RUNTIME_STABILITY_20261017.md) · [Lua conformance](https://github.com/Ikaring45/GModCore/blob/0.2.3/LUA51_CONFORMANCE_STATUS.md) · [GLua analysis](https://github.com/Ikaring45/GModCore/blob/0.2.3/Docs/GLuaAnalysis/01_BOOTSTRAP_MODULES.md) · [Local test corpus](https://github.com/Ikaring45/GModCore/blob/0.2.3/Tests/GModCorpus/README.md)

## Rights

This independent compatibility project is unaffiliated with Facepunch Studios, Valve or Garry Newman. Names and game assets belong to their respective owners. The repository includes the base resources listed in its manifests. Keep content packs built from your installation private. A code license does not grant redistribution rights for game assets.
