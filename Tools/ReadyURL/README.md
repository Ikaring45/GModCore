# Swift Playgrounds packages

**GModApp** exports `GModMainView` from six Swift libraries. The public URL product has no binary targets or custom linker flags. Test the native iPadOS application separately from the editor on the device.

## Source and content

- Run `python3 Tools/ReadyURL/manifest.py check` before pushing. Swift Playgrounds can evaluate the package without context arguments.
- On a Mac, `python3 Tools/ReadyURL/manifest.py developer` adds tests and diagnostic tools and selects the loose client resources. Restore the public definition with `python3 Tools/ReadyURL/manifest.py public`. Windows and Linux use the portable developer targets automatically.
- After changing client resources and their manifest, run `python3 Tools/ReadyURL/client.py --write`. Omit `--write` to check the committed archive. It stores each resource under its original logical path beneath `garrysmod/`. Reads are bounded to a single entry. The virtual filesystem retains manifest spelling.
- Rebuild navigation data with `python3 Tools/ReadyURL/navigation.py`. The stored NAV entries avoid Xcode treating game data as executables.
- Keep local game content packs outside the checkout and release assets.

## Build the documents

Use the original [0.2.0 iPad template](https://github.com/Ikaring45/GModCore/releases/download/0.2.0/GarrysPAD-0.2.0-Playgrounds.swiftpm.zip). Scripts check its digest. All documents retain the template’s iPadOS 26 minimum. The library supports iOS 16 and later.

1. [Build Quick](../../.github/workflows/quick-library.yml) produces separate optimized static libraries and resource bundles for arm64 devices and simulators. [Validate Quick](../../.github/workflows/validate-quick.yml) checks the library source revision, imports the matching bundles, links the document as a Swift executable and runs an Xcode client. Use the device artifact for distribution. The local app uses a relative library search path, so keep the entire directory intact.
2. [Validate Compact](../../.github/workflows/validate-compact.yml) builds the offline source document from `Tools/IVPReference/playgrounds.py` using `--compact --ipad-host path-to-template.zip`. Only Quick and Compact omit the two map BSPs that the playable content pack already supplies.
3. Put the verified Quick and Compact ZIPs in an empty distribution folder and run `python3 Tools/ReadyURL/starter.py path-to-template.zip FULL_RELEASE_REVISION distribution-folder`. This generates the URL starter, replacement view and checksums.
4. [Validate the URL](../../.github/workflows/validate-ready-url.yml) builds an independent consumer with the package fetched from GitHub. The tag check resolves the exact semantic version. The iPad Simulator checks exercise the content picker and the four settings tabs. These tests do not measure the iPad app playground editor’s build time or memory use.
