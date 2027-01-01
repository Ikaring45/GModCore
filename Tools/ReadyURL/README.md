# Swift Playgrounds package validation

The public Apple product is **GModApp**. It exports `GModMainView` through a type alias so the app can link the original game module without emitting duplicate Swift metadata. The other two Swift targets preserve the names of the resource bundles compiled into the library.

## Build modes

- The default URL dependency targets a physical arm64 iPad. It uses Swift targets with explicit source lists and the standard linker setting for an object in the built resources. Apple ld uses the exact name for an input ending in `.o`. The bytes are the original static archive. The bundle also contains a copy of that archive, which costs about 35 MB of local space.
- For an arm64 simulator on macOS, use a local checkout and run `python3 Tools/ReadyURL/manifest.py simulator`. The manifest runs on the host, so it cannot select a device ABI from an Xcode destination.
- For changes to the game itself, run `python3 Tools/ReadyURL/manifest.py developer` to compile all six original modules and enable tests. Windows and Linux use the portable source build automatically.
- Run `python3 Tools/ReadyURL/manifest.py public` and then `python3 Tools/ReadyURL/manifest.py check` before committing. The public manifest must work without a SwiftPM context argument.

## Rebuild Quick

Use the same game sources and resource paths for both SDKs. The 0.2.8 archives come from [the Quick build for both editions](https://github.com/Ikaring45/GModCore/actions/runs/53152891262). On macOS with Xcode, start from a clean checkout.

~~~sh
python3 Tools/ReadyURL/client.py
out="$(mktemp -d)"
for sdk in iphoneos iphonesimulator
do
  PAD_QUICK=1 READY_LIBRARY_ONLY=1 bash Tools/PrebuiltPlaygrounds/build-slice.sh "$sdk" "$out"
done
python3 Tools/ReadyURL/quick.py "$out/iphoneos/libPADRuntime.a" "$out/iphonesimulator/libPADRuntime.a"
python3 Tools/ReadyURL/quick.py
~~~

Commit both archives and the generated hash file together. The Quick workflow compares the app library byte for byte with the matching URL archive. Only the two output files may differ from the compiled source tree under Sources. Run `python3 Tools/ReadyURL/client.py --write` when the underlying client resources change.

## Verify a release

[Validate the URL](../../.github/workflows/validate-ready-url.yml) fetches the public repository from a separate Xcode consumer, checks the three Swift files and both archive hashes, links the device application, verifies resources and type-checks the example view. A tag build resolves the exact semantic version. The simulator test changes only the archive selection in a local copy of the resolved package. [Full source tests](../../.github/workflows/validate-ipados.yml) run in developer mode.

Generate the starter, example view and checksums with `python3 Tools/ReadyURL/starter.py path-to-0.2.0-template.zip FULL_RELEASE_REVISION distribution-folder`. Check the exact tag in Swift Playgrounds on a physical iPad separately. The editor can use different build settings from Xcode.
