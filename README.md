# Garry's PAD / GModCore

Garry's PAD is an experimental Swift and Metal runtime for playing Sandbox on iPad with Lua scripts and assets from your own Garry's Mod installation. It runs local MENU, CLIENT, and SERVER scripts and reads Source content directly.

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

Download and extract the [0.2.4 source tree](https://github.com/Ikaring45/GModCore/archive/refs/tags/0.2.4.zip). Open PowerShell 7 in its root folder. Replace the paths with your Steam library and destination. Add `-PlanOnly` to preview the files before building.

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

[Duplication and local saves](https://github.com/Ikaring45/GModCore/blob/0.2.4/Docs/SandboxSaves.md)

### Add-ons and Workshop

Open Add-ons to select local content and enable trusted scripts. Supported inputs include local Workshop folders and GMA archives. Reopen the map after changing the selection.

The importer can fetch public files when Steam supplies a direct download URL. Review the source and items first. Collections are limited to 256 IDs, eight levels and 256 MiB of expanded selections. The OS can evict cached downloads. Some items require Steam client delivery, additional dependencies, or native modules. The optional author repositories for [Wiremod](https://github.com/wiremod/wire) and [PAC3](https://github.com/CapsAdmin/pac3) can differ from their Workshop releases.

## Changes in 0.2.4

- The public Apple package now exposes **GModApp** through six Swift library targets. There is no binary bridge to resolve, and the app uses the original `GModMainView` directly.
- Ordered the library dependencies to reduce overlapping module builds. The public package uses standard SwiftPM compiler settings. Compact adds local build settings to reduce concurrency further.
- Retained the 0.2.3 VTF, VPK and asset lookup improvements. This update changes how the project builds. It keeps the existing game code, maps, resources and content format.

[Release notes](https://github.com/Ikaring45/GModCore/releases/tag/0.2.4) · [All releases](https://github.com/Ikaring45/GModCore/releases)

## Compatibility and diagnostics

- This is a local Sandbox runtime. Joining PC servers, Steam authentication and full multiplayer prediction are unavailable.
- GLua, VPhysics, weapons, NPC schedules, vehicle types and Toolgun modes have partial coverage. An add-on may call APIs or depend on binary modules that the runtime does not provide.
- Source material combinations, custom loading HTML, schemes and map-specific effects can differ. The renderer supports Studio materials, lightmaps, displacement layers, signed water normals, projected light, shadows and selected reflection and refraction passes.
- Check Q/C reopening, text orientation, touch response, audio, water and distant scenery on your iPad. Simulator checks do not measure physical-device performance.
- When reporting a problem, include the release, iPad model, OS, project type, map, content profile and steps. Look in the console for `[GarrysPAD]`, `[Session]`, `[Loading]`, `[Startup]`, MENU, CLIENT and SERVER. Share a short diagnostic excerpt with personal paths removed.

## Development

Use the [0.2.4 tag](https://github.com/Ikaring45/GModCore/tree/0.2.4) for the code described here. On macOS, run `python3 Tools/ReadyURL/manifest.py developer` to include tests and the Lua diagnostic executable. Run `python3 Tools/ReadyURL/manifest.py public` before committing. Windows and Linux select the portable developer targets automatically. See the [package validation guide](https://github.com/Ikaring45/GModCore/blob/0.2.4/Tools/ReadyURL/README.md).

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

See the [iPadOS workflow](https://github.com/Ikaring45/GModCore/blob/0.2.4/.github/workflows/validate-ipados.yml), [Xcode host](https://github.com/Ikaring45/GModCore/blob/0.2.4/Apps/GarrysPAD/README.md) and [validation runs](https://github.com/Ikaring45/GModCore/actions). The Xcode host requires a development team and signing for device installation.

[Boot sequence](https://github.com/Ikaring45/GModCore/blob/0.2.4/GMOD_BOOT_SEQUENCE.md) · [GameUI resources](https://github.com/Ikaring45/GModCore/blob/0.2.4/GAMEUI_PARITY_2026-10-16.md) · [VGUI stability](https://github.com/Ikaring45/GModCore/blob/0.2.4/VGUI_RUNTIME_STABILITY_20261017.md) · [Lua conformance](https://github.com/Ikaring45/GModCore/blob/0.2.4/LUA51_CONFORMANCE_STATUS.md) · [GLua analysis](https://github.com/Ikaring45/GModCore/blob/0.2.4/Docs/GLuaAnalysis/01_BOOTSTRAP_MODULES.md) · [Local test corpus](https://github.com/Ikaring45/GModCore/blob/0.2.4/Tests/GModCorpus/README.md)

## Rights

This independent compatibility project is unaffiliated with Facepunch Studios, Valve or Garry Newman. Names and game assets belong to their respective owners. The repository includes the base resources listed in its manifests. Keep content packs built from your installation private. A code license does not grant redistribution rights for game assets.
