# Ready package maintenance

The public iOS dependency exposes `GModApp` and uses a local static XCFramework. The application still displays `GModMainView()`. The compiled code includes the six original Swift modules and the small C-callable Swift adapter. Keep the resource target names in Package.swift unchanged because the precompiled SwiftPM accessors resolve those bundle names at runtime.

## Rebuild

1. After updating map data and the asset manifest, run `python3 Tools/ReadyURL/navigation.py` and commit the deterministic stored archive. Xcode mistakes the first four bytes of raw NAV files for an executable header. The source build continues to use the original Maps folder.
2. Run [Rebuild Ready libraries](../../.github/workflows/rebuild-ready.yml) on the intended source revision. Both jobs set `GMOD_BUILD_FROM_SOURCE=1` to build the original modules. Download and extract the two artifacts into separate folders.
3. From the repository root, pass the two folders containing Info.plist to `python3 Tools/ReadyURL/assemble.py Ready-iphoneos Ready-iphonesimulator`. Compare both library hashes with the workflow output and commit the updated XCFramework and `library-hashes.json`.
4. Run [the URL consumer checks](../../.github/workflows/validate-ready-url.yml). The test copies the Xcode host out of the checkout, replaces the local dependency with the public Git URL and verifies the resolved revision. The tag build also exercises exact version resolution. No source-mode environment variable should be set in the consumer.
5. For 0.2.2, run `python3 Tools/ReadyURL/starter.py /path/to/GarrysPAD-0.2.0-Playgrounds.swiftpm.zip FULL_COMMIT_ID empty-output-folder`. It verifies the input document hash, updates both the manifest and the Playgrounds cache, and pins the new revision. The starter and view file are optional.

The package targets iOS 16 or newer. The optional starter retains the template's iPadOS 26 deployment setting. Simulator testing on an Apple silicon Mac does not replace testing in Swift Playgrounds on iPad.
