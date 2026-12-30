## Sandbox and keyboard controls on iPad · 0.2.7

### Sandbox, scripting and rendering

- Local add-on selection shows a preview and requires explicit consent before running scripts. GLua improvements cover scripted entities, weapon ammunition, model filters, input fields, HUD drawing and effects registration.
- Combine soldiers and Metro Police can reload a partially filled magazine or take cover first. New orders also handle standoffs and retreat from a remembered threat. Some schedule IDs still use regular combat decisions.

- PBR materials use metalness, roughness and ambient occlusion on models and world surfaces. The terrain path now handles ShatteredGlass, Cloud and LightmappedTwoTexture. A missing MRAO map defaults to a nonmetallic surface so a missing texture cannot turn a lightmapped wall black. Studio cloak effects use a copy of the scene behind the model. [Source shader inventory](https://github.com/Ikaring45/GModCore/blob/0.2.7/Docs/Source82/shaders.csv) records related entry points. The inventory does not measure visual parity.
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

**Upgrading an existing project?** Update GModCore to **0.2.7**, select **GModApp** and keep the existing `GModMainView()` call. Quick and the URL package use the same precompiled game library.

| Download for iPad | When to choose it |
| --- | --- |
| [Quick](https://github.com/Ikaring45/GModCore/releases/download/0.2.7/GarrysPAD-0.2.7-Quick.swiftpm.zip) | Open a standalone document with the library included. No package download is needed. |
| [URL starter](https://github.com/Ikaring45/GModCore/releases/download/0.2.7/GarrysPAD-0.2.7-Playgrounds.swiftpm.zip) | Open a small project linked to this release. Connect to GitHub on the first run. |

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

2. Select **0.2.7** and add **GModApp**. Keep `MyApp.swift` unchanged.
3. Replace the entire default `ContentView.swift` with the following code. Keep only one copy of the view.

```swift
import SwiftUI
import GModApp

struct ContentView: View {
    var body: some View { GModMainView() }
}
```

4. Tap **Run**. At **Choose ZIP from Files**, select your existing **Playable** or **CompleteBase** game content ZIP. Keep it compressed. The content pack comes from your own installation.

[ContentView.swift](https://github.com/Ikaring45/GModCore/blob/0.2.7/Apps/GarrysPADPlayground/ContentView.swift) · [Apple’s package instructions](https://developer.apple.com/documentation/swift-playgrounds/add-a-swift-package)

### Local add-ons

1. From Home, open **Add-ons → Choose add-ons**. Choose a folder, a single add-on ZIP, a `.gma` or a `*_legacy.bin` file. For several add-ons, choose a parent folder that includes the required dependencies.
2. Review the selection. Turn on **Enable add-ons** only for content you trust. This can run Lua from both the selection and the content pack’s `addons` folder. Selecting a replacement or restarting the app switches execution off.
3. Start a new map for the change to take effect. Resuming the current session keeps its previous selection.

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

### Verification and limits

[Quick libraries](https://github.com/Ikaring45/GModCore/actions/runs/52688610872) · [Quick app](https://github.com/Ikaring45/GModCore/actions/runs/52692372235) · [URL package](https://github.com/Ikaring45/GModCore/actions/runs/52692372144) · [iPadOS and Metal](https://github.com/Ikaring45/GModCore/actions/runs/52692372142) · [Linux](https://github.com/Ikaring45/GModCore/actions/runs/52692372198)

[Setup guide and known issues](https://github.com/Ikaring45/GModCore/blob/0.2.7/README.md)

GLua APIs, NPC schedules, shader combinations, vehicle physics and Workshop dependencies have partial coverage. Some Lua collection steps still run synchronously. Apple SDK builds and iPad Simulator launch checks do not establish physical iPad performance or hardware keyboard delivery in Swift Playgrounds. The paid game and personal content pack are separate. Keep your content pack private.
