# Garry's PAD / GModCore

Garry's PAD is an experimental Swift and Metal runtime for playing Sandbox on iPad with Lua scripts and assets from your own Garry's Mod installation. It runs local MENU, CLIENT, and SERVER scripts and reads Source content directly.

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

### External keyboard

Connect a keyboard to your iPad and start a map. Use **Options → Keyboard** to change the letter, arrow and modifier bindings. Existing assignments take priority, so check this tab if a default key does something else. You can combine the keyboard with touch or enable a mouse in **Options → Mouse**.

| Default keys | Action |
| --- | --- |
| W A S D · Arrow keys | Move · Look around |
| Space · Shift · Ctrl | Jump · Sprint · Crouch |
| J · K · R | Primary attack · Secondary attack · Reload |
| 1 through 9, then 0 | Select a weapon slot. Press again to cycle the weapons you own in that slot. |
| U · X · G | Previous weapon · Next weapon · Drop weapon |
| P · Hold J · Tap K while grabbing | Equip Physgun · Grab · Freeze |
| N / M or mouse wheel · Hold E or T + arrows or mouse | Move a held object closer / farther · Rotate it |
| E · F · V · Z | Use or enter a vehicle · Flashlight · Noclip · Undo |
| In a vehicle | W / S for throttle and reverse, A / D to steer, Space to brake, Ctrl for the handbrake, Shift for boost where supported, E to leave |
| Q · C | Toggle the spawn or context menu. Tap the screen to choose items. |
| Esc | Close Q or C, pause the game, or resume from the pause screen |
| Numeric keypad | Operate bound Sandbox devices independently of the weapon row |

To test the Physgun, spawn a prop in Q, close Q, press **P**, aim with the arrows and hold **J**. While holding it, try the mouse wheel for distance or hold **E** and move the mouse to rotate. Press **K** to freeze it. Aim at the frozen prop and press **R** to release it. The number row, keypad and Esc have fixed roles. Menu text fields take priority over game shortcuts.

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

Download and extract the [0.2.8 source tree](https://github.com/Ikaring45/GModCore/archive/refs/tags/0.2.8.zip). Open PowerShell 7 in its root folder. Replace the paths with your Steam library and destination. Add `-PlanOnly` to preview the files before building.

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

[Duplication and local saves](https://github.com/Ikaring45/GModCore/blob/0.2.8/Docs/SandboxSaves.md)

### Testing the changes on iPad

1. In `gm_construct`, walk from the sun into the garage with a weapon equipped. Compare the hands in shade, then face the water and turn the camera. Reflections remain enabled when the map and settings allow them.
2. Shoot a wood crate and a concrete wall to compare the sounds and impact marks. Press **G** to drop the weapon. It should clear your view and fall to the floor.
3. With the **Gravity Gun**, tap **ALT** or **K** to pick up a nearby movable prop, then **FIRE** or **J** to launch it. The **Physgun** has a separate grab and freeze action.
4. Press **E** or **USE** beside a drivable vehicle. Use the left stick to steer and accelerate. Look around with the right pad, then exit and check that your hands reappear.
5. Open Options and switch between **English** and **日本語**. Try the Q menu and compare item names. Translation coverage depends on the language files in the mounted content.

### Add-ons and Workshop

1. From Home, open **Add-ons → Choose add-ons**. Choose a folder, a single add-on ZIP, a `.gma` or a `*_legacy.bin` file. For several add-ons, choose a parent folder that includes the required dependencies.
2. Review the selection. Turn on **Enable add-ons** only for content you trust. This can run Lua from both the selection and the content pack’s `addons` folder. Selecting a replacement or restarting the app switches execution off.
3. Start a new map for the change to take effect. Resuming the current session keeps its previous selection.

The importer can fetch public files when Steam supplies a direct download URL. Review the source and items first. Collections are limited to 256 IDs, eight levels and 256 MiB of expanded selections. The OS can evict cached downloads. Some items require Steam client delivery, additional dependencies, or native modules. The optional author repositories for [Wiremod](https://github.com/wiremod/wire) and [PAC3](https://github.com/CapsAdmin/pac3) can differ from their Workshop releases.

## Changes in 0.2.8

The Derma menu now starts its refresh loop on appearance and cancels it on disappearance. Both packages use rebuilt libraries without the SwiftUI `_TaskModifier2` references that caused link failures in Swift Playgrounds.

## Changes in 0.2.7

### Sandbox, scripting and rendering

- Local add-on selection shows a preview and requires explicit consent before running scripts. GLua improvements cover scripted entities, weapon ammunition, model filters, input fields, HUD drawing and effects registration.
- Combine soldiers and Metro Police can reload a partially filled magazine or take cover first. New orders also handle standoffs and retreat from a remembered threat. Some schedule IDs still use regular combat decisions.

- PBR materials use metalness, roughness and ambient occlusion on models and world surfaces. The terrain path now handles ShatteredGlass, Cloud and LightmappedTwoTexture. A missing MRAO map defaults to a nonmetallic surface so a missing texture cannot turn a lightmapped wall black. Studio cloak effects use a copy of the scene behind the model. [Source shader inventory](https://github.com/Ikaring45/GModCore/blob/0.2.8/Docs/Source82/shaders.csv) records related entry points. The inventory does not measure visual parity.
- Rotating objects can hit more than one body in a single step. The solver carries a late collision across a tick boundary, refreshes existing contact pairs after another impact and wakes sleeping bodies for new constraints.
- The Toolgun duplicator keeps hydraulic limits, speed, keys and the physics material and gravity of a prop. Fixed hydraulics and muscles each restore their own guide. Removing one leaves separate sliders in place. The duplicator reads both stock and older PAD hydraulic fields and clears auxiliary constraints and key bindings on a failed paste.
- Server scripts can direct an NPC toward a position or target, query its last sighting, clear a schedule or freeze the NPC. Only a subset of the 88 schedule identifiers has a specific handler. Examples include a medic citizen healing allies, a Hunter firing volleys, an Antlion Guard charging, a Vortigaunt winding up an electrical attack a fast zombie leaping and a poison zombie throwing a headcrab.
- GLua adds cone and [ray queries](https://wiki.facepunch.com/gmod/ents.FindAlongRay), replicated spawn flags, frame deltas, console output and surface state queries. See the [entity query](https://wiki.facepunch.com/gmod/ents.FindInCone) and [NPC schedule](https://wiki.facepunch.com/gmod/Enums/SCHED) references.
- Lua splits weak table processing, finalizers, remarking, retention and sweeping across collection steps. A single finalizer or a coroutine shutdown can still take longer than one frame.

### Controls, performance and other changes

- Quick and the URL package use the same rebuilt game library. A release check compares the library bytes for each Apple SDK.
- Water and mirror views on maps such as `gm_construct` skip geometry outside each camera's frustum or behind its clip plane. Camera movement reuses texture and geometry checks, and updates the playfield separately from the touch controls.
- Hands and weapons use nearby BSP lighting and sky visibility. This approximates shelter with light probes. Physgun glow follows the weapon tint.
- Weapon sound names resolve through mounted sound scripts. Bullets use the struck surface to select decals and sound. A short moving tracer replaces the large yellow impact marker.
- Dropped weapons fall from in front of the player. Driving hides first-person arms and switches the touch controls to brake, park, boost and exit. Walking controls have larger touch targets.
- The language selection in Options applies to live VGUI text. English and Japanese labels use the available phrase and object names. Add-ons can still display untranslated text.
- The simulation keeps elapsed movement ticks when multiple draws arrive between updates. The thumbstick uses radial travel, so diagonal movement can reach full speed. The fixed-step catch-up limit is eight ticks.
- The Physgun uses the model's animated muzzle, a tapered beam and contact glow. Sweep the beam onto an object without releasing Fire. Use the mouse wheel or hold Near or Far to change distance. Press E or T and move the mouse or use the arrows to rotate while holding an object.
- Mounted models supply weapon draw and Physgun fire, hold and freeze sequences. Falling props select an impact sound using the materials and relative contact speed. Resting contacts stay quiet.
- The distant city in `gm_flatgrass` blends over the sky terrain. Its position follows the map, so only some directions show buildings.
- Lua now preserves local bindings across redeclarations and protects temporary values during collection. Table graph marking runs in slices. VGUI paints raised panels after ordinary siblings and reuses unchanged layout snapshots. Lua checks the native stack on Apple platforms and Windows. Replacing package searchers releases old references, and clearing the package global preserves cached modules.
- The game reuses immutable meshes for matching vehicles and ragdolls, while each actor keeps its own pose, input and shadow. Decal projection checks nearby groups of triangles. If there is no clear path to walkable ground, Use keeps you in the vehicle.
- Game sounds load from archives on a worker queue. Impact volume and stereo position use the listener's location at the time of the sound. The icon browser applies literal searches to both visible icons and arriving batches.
- New Workshop downloads keep the selected and mounted files. The app trims its unused, unchanged downloads to eight items and 256 MiB. It leaves external files and older downloads without ownership records alone.
- BSP loading checks for invalid coordinates and decodes supported Valve LZMA lumps within size limits.
- Keyboard controls now cover continuous aim, firing, weapon slots and Physgun manipulation. Holding Q or C sends one toggle per press. Touch and hardware inputs can share a device key.
- Local Sandbox saves restore weapon order, the equipped weapon and both magazines. Loading clears pending shots and live projectiles. Older saves without loadout data keep the current inventory.
- NPCs use class and individual relationship priorities for targeting. Mobile NPCs can retreat from feared targets. Friendly-fire checks account for allies and squad members.
- Buttons release held devices when removed or reassigned. Releasing one control keeps the output active while another control still holds it.
- For an iPad Simulator build from a Mac checkout, run `python3 Tools/ReadyURL/manifest.py simulator` first. Restore the device selection with `python3 Tools/ReadyURL/manifest.py public`.

[Release notes](https://github.com/Ikaring45/GModCore/blob/0.2.8/RELEASE_NOTES_0.2.8.md) · [All releases](https://github.com/Ikaring45/GModCore/releases)

## Compatibility and diagnostics

- This is a local Sandbox runtime. Joining PC servers, Steam authentication and full multiplayer prediction are unavailable.
- GLua, VPhysics, weapons, NPC schedules, vehicle types and Toolgun modes have partial coverage. An add-on may call APIs or depend on binary modules that the runtime does not provide.
- Source material combinations, custom loading HTML, schemes and map-specific effects can differ. The renderer supports Studio materials, lightmaps, displacement layers, signed water normals, projected light, shadows and selected reflection and refraction passes.
- Check Q/C reopening, text orientation, touch response, audio, water and distant scenery on your iPad. Simulator checks do not measure physical-device performance.
- When reporting a problem, include the release, iPad model, OS, project type, map, content profile and steps. Look in the console for `[GarrysPAD]`, `[Session]`, `[Loading]`, `[Startup]`, MENU, CLIENT and SERVER. Share a short diagnostic excerpt with personal paths removed.

## Development

Use the [0.2.8 tag](https://github.com/Ikaring45/GModCore/tree/0.2.8) for the code described here. On macOS, run `python3 Tools/ReadyURL/manifest.py developer` to include tests and the Lua diagnostic executable. Run `python3 Tools/ReadyURL/manifest.py public` before committing. Windows and Linux select the portable developer targets automatically. See the [package validation guide](https://github.com/Ikaring45/GModCore/blob/0.2.8/Tools/ReadyURL/README.md).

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

See the [iPadOS workflow](https://github.com/Ikaring45/GModCore/blob/0.2.8/.github/workflows/validate-ipados.yml), [Xcode host](https://github.com/Ikaring45/GModCore/blob/0.2.8/Apps/GarrysPAD/README.md) and [validation runs](https://github.com/Ikaring45/GModCore/actions). The Xcode host requires a development team and signing for device installation.

[Boot sequence](https://github.com/Ikaring45/GModCore/blob/0.2.8/GMOD_BOOT_SEQUENCE.md) · [GameUI resources](https://github.com/Ikaring45/GModCore/blob/0.2.8/GAMEUI_PARITY_2026-10-16.md) · [VGUI stability](https://github.com/Ikaring45/GModCore/blob/0.2.8/VGUI_RUNTIME_STABILITY_20261017.md) · [Lua conformance](https://github.com/Ikaring45/GModCore/blob/0.2.8/LUA51_CONFORMANCE_STATUS.md) · [GLua analysis](https://github.com/Ikaring45/GModCore/blob/0.2.8/Docs/GLuaAnalysis/01_BOOTSTRAP_MODULES.md) · [Local test corpus](https://github.com/Ikaring45/GModCore/blob/0.2.8/Tests/GModCorpus/README.md)

## Rights

This independent compatibility project is unaffiliated with Facepunch Studios, Valve or Garry Newman. Names and game assets belong to their respective owners. The repository includes the base resources listed in its manifests. Keep content packs built from your installation private. A code license does not grant redistribution rights for game assets.
