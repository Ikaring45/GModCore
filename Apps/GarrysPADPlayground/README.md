# Garry's PAD in Swift Playgrounds

This is the thin App Playground host. The game runtime remains the `GModApp`
library product in this repository; the large user-owned game content stays in
one local ZIP and is never committed to GitHub.

## Use the public URL on iPad

1. Open an existing app playground or create an **App**. Skip the standalone Ready and Compact projects, which already embed the runtime.
2. Update GModCore to **0.2.2**. If it is missing, use **+ → Swift Package**, enter `https://github.com/Ikaring45/GModCore`, choose **0.2.2**, and enable **GModApp**.
3. If the app already calls `GModMainView()`, keep it. Otherwise replace the default view with [ContentView.swift](ContentView.swift). The [optional starter](https://github.com/Ikaring45/GModCore/releases/download/0.2.2/GarrysPAD-0.2.2-Playgrounds.swiftpm.zip) includes this step and the dependency for iPadOS 26.
4. Keep `GarrysPAD_Content_Playable.zip` in **Files** or **iCloud Drive**. Do
   not add the multi-gigabyte ZIP to the App Playground's Resources.
5. Run the app, tap **Choose ZIP from Files**, and select the ZIP. Do not unzip
   it. The saved Files permission is reused on later launches.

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
