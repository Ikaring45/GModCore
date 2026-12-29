# Garry's PAD 0.2.1 for iPad

**Try Ready first if Swift Playgrounds closes or takes too long to build.** This release packages the tested 0.2.0 game code as version 0.2.1, build 201. It keeps the same graphics, physics, maps and game resources.

## Downloads

| File | When to use it |
| --- | --- |
| [Ready · 57 MB](https://github.com/Ikaring45/GModCore/releases/download/0.2.1/GarrysPAD-0.2.1-Ready.swiftpm.zip) | Six arm64 libraries are prebuilt. Only two Swift host files need to compile on the iPad. Open **Garry's PAD Ready.swiftpm**. |
| [Compact · 49 MB](https://github.com/Ikaring45/GModCore/releases/download/0.2.1/GarrysPAD-0.2.1-Compact.swiftpm.zip) | Use this if Playgrounds rejects the binary target. All Swift sources are local. The build requests fewer simultaneous compiler jobs and may take longer. Open **Garry's PAD Local.swiftpm**. |
| [Unsigned IPA · 56 MB](https://github.com/Ikaring45/GModCore/releases/download/0.2.1/GarrysPAD-0.2.1-Unsigned.ipa) | Standalone arm64 app for iOS or iPadOS 16 and later. Requires valid Apple signing and provisioning before installation. Tapping the download in Files will not install it. |

## Run in Swift Playgrounds

1. On iPadOS 26 or later, download **one** project ZIP above in Safari. Save it in a new folder in Files so you keep your existing app and saves.
2. Tap the app ZIP to extract it. Open the resulting **.swiftpm** document in Swift Playgrounds and tap **Run**. Neither app needs a Git checkout.
3. At the picker, choose your existing **game content ZIP**. Keep the content ZIP compressed. Reuse your Playable or CompleteBase pack from your own installation.

## Verification and limits

The [device build](https://github.com/Ikaring45/GModCore/actions/runs/52428073464) linked the prebuilt libraries in an Xcode host. An [iPad Simulator UI test](https://github.com/Ikaring45/GModCore/actions/runs/52425663629/job/162172392232) reached the content picker and exercised four settings tabs. The [Compact build](https://github.com/Ikaring45/GModCore/actions/runs/52428073406) compiled the Swift libraries with the iOS SDK. Only the version metadata changed for this release.

Physical iPad testing in Swift Playgrounds remains pending. Playgrounds may reject local binary targets or override compiler settings. The standalone IPA is unsigned. This is an experimental local Sandbox runtime and retains the [known gameplay limitations of 0.2.0](https://github.com/Ikaring45/GModCore/releases/tag/0.2.0).

[Setup and controls](https://github.com/Ikaring45/GModCore/blob/0.2.1/README.md) · [SHA-256 checksums](https://github.com/Ikaring45/GModCore/releases/download/0.2.1/SHA256SUMS.txt) · [Third-party notices](https://github.com/Ikaring45/GModCore/tree/0.2.1/Notices/Source)
