# Swift Playgrounds package maintenance

The public Apple package builds six Swift modules. **GModApp** exposes the original `GModMainView`. Preserve the source order, target names and resources shared with the offline document. The legacy prebuilt experiments under Tools do not participate in the public graph.

## Build and validate

1. Run `python3 Tools/ReadyURL/manifest.py check` to check the public manifest. Swift Playgrounds can evaluate Package.swift without a SwiftPM context. Keep file discovery, environment queries and binary targets out of that manifest.
2. For local XCTest and command-line work on a Mac, use `python3 Tools/ReadyURL/manifest.py developer`. Switch back with `python3 Tools/ReadyURL/manifest.py public`. This toggles developer tools and tests only. Windows and Linux keep their portable targets.
3. After changing map navigation data or its manifest, run `python3 Tools/ReadyURL/navigation.py`. The stored NAV entries preserve the original bytes and avoid Xcode misidentifying raw map files as executables.
4. The [URL consumer checks](../../.github/workflows/validate-ready-url.yml) resolve the public repository in a separate Xcode host. They verify all six targets, the source file lists, build settings, the app’s resource hashes and the matching Git revision. The tag build uses exact version resolution.
5. [Compact validation](../../.github/workflows/validate-compact.yml) packages the same Swift definitions with local compiler settings. Download the verified Compact ZIP into an output folder. Run `python3 Tools/ReadyURL/starter.py /path/to/GarrysPAD-0.2.0-Playgrounds.swiftpm.zip FULL_COMMIT_ID output-folder` to generate the URL starter, matching view and release checksums. The original template is checked by hash.

The package targets iOS 16 or later. The two optional documents retain the template’s iPadOS 26 deployment setting. Physical device testing is separate from SDK and simulator checks.
