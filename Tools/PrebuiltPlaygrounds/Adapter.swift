import Foundation
import GModApp
import GModGameAssets
import SwiftUI

// Cross the module boundary with an opaque reference. The app consumes the
// reference immediately and keeps the same SwiftUI view hierarchy.
@MainActor
@_cdecl("PADCreateRoot")
public func makeRoot() -> UnsafeMutableRawPointer {
    #if targetEnvironment(simulator)
    if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
        do {
            let client = try GModGameAssets.clientContentManifest()
            let maps = try GModGameAssets.manifest()
            precondition(client.fileCount == 2162 && maps.assets.count == 6)
            for map in GModBundledMap.allCases {
                for kind in GModBundledMapAssetKind.allCases {
                    _ = try GModGameAssets.url(for: map, kind: kind)
                }
            }
            let fonts = GModBundledFontRegistry.shared.registerAllFonts()
            precondition(fonts.succeeded && fonts.bundledFileCount > 0)
        } catch {
            fatalError("Prebuilt resource probe failed: \(error)")
        }
    }
    #endif
    let root = AnyView(GModMainView())
    return Unmanaged.passRetained(root as AnyObject).toOpaque()
}
