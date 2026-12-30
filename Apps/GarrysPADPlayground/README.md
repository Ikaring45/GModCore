# Garry's PAD in Swift Playgrounds

## Swift Playgrounds on iPad · [0.2.7](https://github.com/Ikaring45/GModCore/releases/tag/0.2.7)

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

### What to expect on the first run

For a URL project, Git downloads the repository and Playgrounds must copy resources and link the app. The package compiles three small Swift files plus generated resource accessors. The six game modules are precompiled. The first download may take longer than a later build. The Apple SDK and simulator checks do not measure build time or memory in the iPad editor.

| Symptom | What to try |
| --- | --- |
| `PACKAGE-TARGET:PADRuntime` or `Could not decode ContextModel parameter` | Confirm the resolved commit matches the intended project. If the old reference is stuck, remove only the package and add it again. |
| `Quick.o` missing or `GarrysPADQuickRoot` undefined | The editor may handle library search paths differently. Try the standalone Quick document or the older [source-only 0.2.5 Compact app](https://github.com/Ikaring45/GModCore/releases/download/0.2.5/GarrysPAD-0.2.5-Compact.swiftpm.zip). Open either as its own document. |
| `No such module 'GModApp'` | Select **GModApp** in the package’s products. |
| Run stops or the editor closes | Record the first error, iPad model, iPadOS and Playgrounds versions. A simulator test cannot establish how the editor links on your device. |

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
and view for Resume Game. See the [compatibility notes](../../README.md#compatibility-and-diagnostics) for current limits.

If the ZIP cannot be opened, the app reports the error and lets you choose a different pack.

### Testing the changes on iPad

1. In `gm_construct`, walk from the sun into the garage with a weapon equipped. Compare the hands in shade, then face the water and turn the camera. Reflections remain enabled when the map and settings allow them.
2. Shoot a wood crate and a concrete wall to compare the sounds and impact marks. Press **G** to drop the weapon. It should clear your view and fall to the floor.
3. With the **Gravity Gun**, tap **ALT** or **K** to pick up a nearby movable prop, then **FIRE** or **J** to launch it. The **Physgun** has a separate grab and freeze action.
4. Press **E** or **USE** beside a drivable vehicle. Use the left stick to steer and accelerate. Look around with the right pad, then exit and check that your hands reappear.
5. Open Options and switch between **English** and **日本語**. Try the Q menu and compare item names. Translation coverage depends on the language files in the mounted content.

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
