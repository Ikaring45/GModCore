# GModCore 0.2.0 for iPad

This release brings the Sandbox changes since 0.1.88 into one Swift Playgrounds project. Try a Combine squad on `gm_flatgrass`, then take the Airboat from the shore into the pool on `gm_construct`.

## Download and run

Use iPadOS 26 or later. Choose **one** app archive.

- **[Sources](https://github.com/Ikaring45/GModCore/releases/download/0.2.0/GarrysPAD-0.2.0-Sources.swiftpm.zip)** includes the Swift sources. This is the easiest option if Git resolution has failed on your iPad.
- **[Playgrounds](https://github.com/Ikaring45/GModCore/releases/download/0.2.0/GarrysPAD-0.2.0-Playgrounds.swiftpm.zip)** is the small project. Swift Playgrounds fetches the pinned GModCore package from GitHub.

Extract the app archive in a fresh folder in Files. Open **Garry's PAD Local.swiftpm** or **Garry's PAD.swiftpm** in Swift Playgrounds and tap Run. At the content picker, select the **still-compressed game content ZIP** from your own installation. A working Playable or CompleteBase content pack can be reused. The release downloads do not include your game installation.

[Setup, content pack creation and controls](https://github.com/Ikaring45/GModCore/blob/0.2.0/README.md) · [SHA-256 checksums](https://github.com/Ikaring45/GModCore/releases/download/0.2.0/SHA256SUMS.txt)

## What's new since 0.1.88

- **NPCs** share enemy sightings within a squad, take turns firing, check friendly lines of fire and search for cover. Combine soldiers can reload and throw timed grenades. Police use melee attacks, headcrabs leap and bite, and zombies can knock props aside.
- **Physgun and vehicles** support grabbing individual ragdoll parts and vehicle bodies. Airboats use four support points, buoyancy, directional drag and steering. APCs use the shared suspension, tire and transmission model.
- **Toolgun** supports separate visual ropes and physical constraints. Winch, Hydraulic and Muscle respond to their Lua controllers. Slider and Pulley use moving endpoints.
- **GLua** adds per-pellet post-fire hooks, hull traces, editable damage callbacks, effect suppression, hit-bone impulses and sky and no-draw flags. Local saves restore supported actor poses, and the context menu can target live objects.
- **Rendering** updates animated textures, water, refraction in secondary views, HDR passes and Studio materials including Refract, Core, Modulate and VortWarp.
- **Physics** improves the timing of contact, sliding, stacking and multiple impacts. The Airboat uses additional rebound damping during resurfacing.

## Compatibility

This remains an experimental local Sandbox runtime. Some NPC schedules, Toolgun modes, GLua APIs, binary add-ons and shader combinations are incomplete. Physics trajectories can still diverge. PC server play and Steam-client-only downloads are unavailable. Build and simulator results do not establish performance or input behavior on a physical iPad.

Keep the earlier project and saves until you have tried this build.
