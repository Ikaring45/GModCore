# Local Sandbox saves

Use **Q → Saves → Save game** or `gm_save`. Choose **Load** on a save for the current map, or run `gm_load saves/<name>.gms`. The menu displays up to eight saves per page. The host stores files under `saves` in the configured `sandboxSaveDirectory`. Without that directory they live only in the session.

## What comes back

- Player position, view, movement mode, health, armor and reserve ammunition.
- In the gameplay preview after 0.2.6, the ordered weapon list, selected weapon and both magazines. A missing weapon needs a weapon definition in the mounted content. An empty inventory restores as empty. Older saves that lack the loadout field keep the current inventory.
- Physics props, appearance, frozen and gravity settings, supported constraints and world anchors.
- Supported actors, including NPC health and squad settings, vehicle wheel and chassis state, and ragdoll body poses when their Studio data is available.

The game reuses owned weapons and can reclaim a matching weapon the player dropped. It creates missing weapons before replacing the scene and checks each saved class against the current game. Loading clears ongoing native shots, reloads, charges and zoom. It does not replay an in-progress attack.

Local saves contain a map name and compressed JSON. They reference installed assets, so keep the same content pack mounted. Custom Lua variables, scripted device wiring, temporary NPC relationship overrides and arbitrary PC or Workshop saves are outside this format. The Duplicator still copies connected physics props separately from the player and the world.

## Check a save

1. Equip two weapons and partly empty a magazine. Save with the second weapon selected.
2. Drop the first weapon, remove the second and equip another one.
3. Load the save on the same map. Check the order, selected weapon, both clips and reserve ammo after the next tick.
4. Load again. The inventory and ammunition should stay the same.
