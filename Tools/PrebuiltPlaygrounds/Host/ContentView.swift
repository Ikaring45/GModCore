import PADRuntime
import SwiftUI

@MainActor
public struct ContentView: View {
    private let root: AnyView

    public init() {
        let box = Unmanaged<AnyObject>.fromOpaque(PADCreateRoot()).takeRetainedValue()
        root = box as! AnyView
    }

    public var body: some View { root }
}
