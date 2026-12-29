# Garry's PAD / GModCore

Garry's PAD is an experimental Swift and Metal runtime for playing Sandbox on iPad with Lua scripts and assets from your own Garry's Mod installation. It runs local MENU, CLIENT, and SERVER scripts and reads Source content directly.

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

Download and extract the [0.2.5 source tree](https://github.com/Ikaring45/GModCore/archive/refs/tags/0.2.5.zip). Open PowerShell 7 in its root folder. Replace the paths with your Steam library and destination. Add `-PlanOnly` to preview the files before building.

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

[Duplication and local saves](https://github.com/Ikaring45/GModCore/blob/0.2.5/Docs/SandboxSaves.md)

### Add-ons and Workshop

Open Add-ons to select local content and enable trusted scripts. Supported inputs include local Workshop folders and GMA archives. Reopen the map after changing the selection.

The importer can fetch public files when Steam supplies a direct download URL. Review the source and items first. Collections are limited to 256 IDs, eight levels and 256 MiB of expanded selections. The OS can evict cached downloads. Some items require Steam client delivery, additional dependencies, or native modules. The optional author repositories for [Wiremod](https://github.com/wiremod/wire) and [PAC3](https://github.com/CapsAdmin/pac3) can differ from their Workshop releases.

## Changes in 0.2.5

- Quick moves compilation of the six game modules to the Mac build. The iPad compiles two Swift files and links the optimized game locally. The URL package remains Swift-only.
- Compact drops from 2,588 files to 425 and from 119.5 MB to 35.7 MB when extracted. Quick and Compact read both BSPs from the existing playable content ZIP. Neither document needs a Git fetch.
- The URL package, Compact and Quick share an indexed archive of 2,162 unchanged resources. The menu and game sessions read that archive directly. This keeps font, Lua, texture and map quality intact.

[Release notes](https://github.com/Ikaring45/GModCore/releases/tag/0.2.5) · [All releases](https://github.com/Ikaring45/GModCore/releases)

## Compatibility and diagnostics

- This is a local Sandbox runtime. Joining PC servers, Steam authentication and full multiplayer prediction are unavailable.
- GLua, VPhysics, weapons, NPC schedules, vehicle types and Toolgun modes have partial coverage. An add-on may call APIs or depend on binary modules that the runtime does not provide.
- Source material combinations, custom loading HTML, schemes and map-specific effects can differ. The renderer supports Studio materials, lightmaps, displacement layers, signed water normals, projected light, shadows and selected reflection and refraction passes.
- Check Q/C reopening, text orientation, touch response, audio, water and distant scenery on your iPad. Simulator checks do not measure physical-device performance.
- When reporting a problem, include the release, iPad model, OS, project type, map, content profile and steps. Look in the console for `[GarrysPAD]`, `[Session]`, `[Loading]`, `[Startup]`, MENU, CLIENT and SERVER. Share a short diagnostic excerpt with personal paths removed.

## Development

Use the [0.2.5 tag](https://github.com/Ikaring45/GModCore/tree/0.2.5) for the code described here. On macOS, run `python3 Tools/ReadyURL/manifest.py developer` to include tests and the Lua diagnostic executable. Run `python3 Tools/ReadyURL/manifest.py public` before committing. Windows and Linux select the portable developer targets automatically. See the [package validation guide](https://github.com/Ikaring45/GModCore/blob/0.2.5/Tools/ReadyURL/README.md).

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

See the [iPadOS workflow](https://github.com/Ikaring45/GModCore/blob/0.2.5/.github/workflows/validate-ipados.yml), [Xcode host](https://github.com/Ikaring45/GModCore/blob/0.2.5/Apps/GarrysPAD/README.md) and [validation runs](https://github.com/Ikaring45/GModCore/actions). The Xcode host requires a development team and signing for device installation.

[Boot sequence](https://github.com/Ikaring45/GModCore/blob/0.2.5/GMOD_BOOT_SEQUENCE.md) · [GameUI resources](https://github.com/Ikaring45/GModCore/blob/0.2.5/GAMEUI_PARITY_2026-10-16.md) · [VGUI stability](https://github.com/Ikaring45/GModCore/blob/0.2.5/VGUI_RUNTIME_STABILITY_20261017.md) · [Lua conformance](https://github.com/Ikaring45/GModCore/blob/0.2.5/LUA51_CONFORMANCE_STATUS.md) · [GLua analysis](https://github.com/Ikaring45/GModCore/blob/0.2.5/Docs/GLuaAnalysis/01_BOOTSTRAP_MODULES.md) · [Local test corpus](https://github.com/Ikaring45/GModCore/blob/0.2.5/Tests/GModCorpus/README.md)

## Rights

This independent compatibility project is unaffiliated with Facepunch Studios, Valve or Garry Newman. Names and game assets belong to their respective owners. The repository includes the base resources listed in its manifests. Keep content packs built from your installation private. A code license does not grant redistribution rights for game assets.
