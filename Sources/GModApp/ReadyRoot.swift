#if canImport(PADRuntime)
import PADRuntime
import SwiftUI

// The linked library already owns the GModApp.GModMainView type metadata.
// A source alias keeps the public spelling without defining that symbol twice.
public typealias GModMainView = PADReadyRoot

@MainActor
public struct PADReadyRoot: View {
    private let root: AnyView

    public init() {
        let box = Unmanaged<AnyObject>.fromOpaque(PADCreateRoot()).takeRetainedValue()
        root = box as! AnyView
    }

    public var body: some View { root }
}
#endif
