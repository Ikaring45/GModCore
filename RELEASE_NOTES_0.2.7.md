## Sandbox and keyboard controls on iPad

- Quick and the URL package use the same rebuilt game library. A release check compares the library bytes for each Apple SDK.
- Keyboard controls now cover continuous aim, firing, weapon slots and Physgun manipulation. Holding Q or C sends one toggle per press. Touch and hardware inputs can share a device key.
- Local Sandbox saves restore weapon order, the equipped weapon and both magazines. Loading clears pending shots and live projectiles. Older saves without loadout data keep the current inventory.
- NPCs use class and individual relationship priorities for targeting. Mobile NPCs can retreat from feared targets. Friendly-fire checks account for allies and squad members.
- Buttons release held devices when removed or reassigned. Releasing one control keeps the output active while another control still holds it.

**[Download Quick](https://github.com/Ikaring45/GModCore/releases/download/0.2.7/GarrysPAD-0.2.7-Quick.swiftpm.zip)** to play without fetching a package from GitHub. **[Download the URL starter](https://github.com/Ikaring45/GModCore/releases/download/0.2.7/GarrysPAD-0.2.7-Playgrounds.swiftpm.zip)** if you want to update through Swift Package Manager. Both editions include the same precompiled game code for arm64 iPads. Both need a game content ZIP from your own installation.

**Upgrading the URL package?** Update **GModCore** to **0.2.7**, keep **GModApp** selected and press **Run**. If your view already calls `GModMainView()`, keep it. No extra framework or source files are needed.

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

[Download ContentView.swift](https://github.com/Ikaring45/GModCore/releases/download/0.2.7/ContentView.swift) · [Apple’s package instructions](https://developer.apple.com/documentation/swift-playgrounds/add-a-swift-package)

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
| N / M · T + arrows | Move a held object closer / farther · Rotate it |
| E · F · V · Z | Use or enter a vehicle · Flashlight · Noclip · Undo |
| Q · C | Toggle the spawn or context menu. Tap the screen to choose items. |
| Esc | Close Q or C, pause the game, or resume from the pause screen |
| Numeric keypad | Operate bound Sandbox devices independently of the weapon row |

To test the Physgun, spawn a prop in Q, close Q, press **P**, aim with the arrows and hold **J**. Press **K** to freeze it. Aim at the frozen prop and press **R** to release it. The number row, keypad and Esc have fixed roles. Menu text fields take priority over game shortcuts.

### Verification and limits

[Quick library build](https://github.com/Ikaring45/GModCore/actions/runs/52541956686) · [Apple host and tests](https://github.com/Ikaring45/GModCore/actions/runs/52541956940) · [File checksums](https://github.com/Ikaring45/GModCore/releases/download/0.2.7/SHA256SUMS.txt) · [Guide and known issues](https://github.com/Ikaring45/GModCore/blob/0.2.7/README.md)

Apple SDK builds and iPad Simulator launch checks do not establish physical iPad performance or hardware keyboard delivery in Swift Playgrounds. The paid game and personal content pack are separate. Keep your content pack private.
