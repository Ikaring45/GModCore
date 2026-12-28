# Garry's PAD / GModCore

Garry's PAD is an experimental Swift and Metal runtime for playing Sandbox on iPad with Lua scripts and assets from your own Garry's Mod installation. It runs local MENU, CLIENT, and SERVER scripts and reads Source content directly.

## Install 0.2.0 on iPad

Use **iPadOS 26 or later** and Swift Playgrounds. Choose one project.

| Download | What it contains |
| --- | --- |
| [Sources.swiftpm.zip](https://github.com/Ikaring45/GModCore/releases/download/0.2.0/GarrysPAD-0.2.0-Sources.swiftpm.zip) | Recommended for a first run. Includes the Swift targets locally and needs no Git checkout. |
| [Playgrounds.swiftpm.zip](https://github.com/Ikaring45/GModCore/releases/download/0.2.0/GarrysPAD-0.2.0-Playgrounds.swiftpm.zip) | Smaller app document with the dependency pinned to 0.2.0. Allow network access for the first package resolution. |

1. Save the **app ZIP** in a new folder in Files. Tap it to extract the project. Keep your earlier project in a different folder.
2. Open the extracted `Garry's PAD Local.swiftpm` or `Garry's PAD.swiftpm` in Swift Playgrounds. Tap Run.
3. At the content picker, select your **game content ZIP**. Keep this second ZIP compressed. If you already have a working Playable or CompleteBase pack, use it here.
4. From Home, start a new game on `gm_flatgrass` or `gm_construct`. The latter has a pool for testing the Airboat.

If dependency resolution fails or a copied project opens an older version, open the Sources document in a fresh folder. No C or C++ target needs to compile on the iPad.

[Release notes](RELEASE_NOTES_0.2.0.md) · [Checksums](https://github.com/Ikaring45/GModCore/releases/download/0.2.0/SHA256SUMS.txt) · [All releases](https://github.com/Ikaring45/GModCore/releases)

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

Open PowerShell 7 in the repository root. Replace the paths with your Steam library and destination. Add `-PlanOnly` to preview the files before building.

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

[Duplication and local saves](Docs/SandboxSaves.md)

### Add-ons and Workshop

Open Add-ons to select local content and enable trusted scripts. Supported inputs include local Workshop folders and GMA archives. Reopen the map after changing the selection.

The importer can fetch public files when Steam supplies a direct download URL. Review the source and items first. Collections are limited to 256 IDs, eight levels and 256 MiB of expanded selections. The OS can evict cached downloads. Some items require Steam client delivery, additional dependencies, or native modules. The optional author repositories for [Wiremod](https://github.com/wiremod/wire) and [PAC3](https://github.com/CapsAdmin/pac3) can differ from their Workshop releases.

## Compatibility and diagnostics

- This is a local Sandbox runtime. Joining PC servers, Steam authentication and full multiplayer prediction are unavailable.
- GLua, VPhysics, weapons, NPC schedules, vehicle types and Toolgun modes have partial coverage. An add-on may call APIs or depend on binary modules that the runtime does not provide.
- Source material combinations, custom loading HTML, schemes and map-specific effects can differ. The renderer supports Studio materials, lightmaps, displacement layers, signed water normals, projected light, shadows and selected reflection and refraction passes.
- Check Q/C reopening, text orientation, touch response, audio, water and distant scenery on your iPad. Simulator checks do not measure physical-device performance.
- When reporting a problem, include the release, iPad model, OS, project type, map, content profile and steps. Look in the console for `[GarrysPAD]`, `[Session]`, `[Loading]`, `[Startup]`, MENU, CLIENT and SERVER. Share a short diagnostic excerpt with personal paths removed.

## Development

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

See the [iPadOS workflow](.github/workflows/validate-ipados.yml), [Xcode host](Apps/GarrysPAD/README.md) and [validation runs](https://github.com/Ikaring45/GModCore/actions). The Xcode host requires a development team and signing for device installation.

[Boot sequence](GMOD_BOOT_SEQUENCE.md) · [GameUI resources](GAMEUI_PARITY_2026-10-16.md) · [Lua conformance](LUA51_CONFORMANCE_STATUS.md) · [GLua analysis](Docs/GLuaAnalysis/01_BOOTSTRAP_MODULES.md) · [Local test corpus](Tests/GModCorpus/README.md)

## Rights

This independent compatibility project is unaffiliated with Facepunch Studios, Valve or Garry Newman. Names and game assets belong to their respective owners. The repository includes the base resources listed in its manifests. Keep content packs built from your installation private. A code license does not grant redistribution rights for game assets.
