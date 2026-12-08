import SwiftUI

@main
@MainActor
struct GlassDropApp: App {
    @State private var transfers = TransferStore()
    @State private var updates = UpdateStore()

    var body: some Scene {
        WindowGroup {
            ContentView(store: transfers, updates: updates)
        }
    }
}
