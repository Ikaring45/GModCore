import SwiftUI

// The precompiled game defines GModApp.GModMainView. Keep its public
// spelling without emitting a second copy of the original type metadata.
public typealias GModMainView = PADQuickRoot

@MainActor
@_silgen_name("GarrysPADQuickRoot")
private func makeQuickRoot() -> UnsafeMutableRawPointer

@MainActor
public struct PADQuickRoot: View {
    private let root: AnyView

    public init() {
        let retained = Unmanaged<AnyObject>.fromOpaque(makeQuickRoot())
        root = retained.takeRetainedValue() as! AnyView
    }

    public var body: some View { root }
}
