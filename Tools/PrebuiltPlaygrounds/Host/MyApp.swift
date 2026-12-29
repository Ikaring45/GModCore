import SwiftUI

@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("garrys-pad-root")
                .accessibilityLabel("Garry's PAD")
        }
    }
}
