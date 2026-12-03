import SwiftUI

@main
struct KouDianDianApp: App {
    @StateObject private var store = MahjongStore()

    var body: some Scene {
        WindowGroup {
            MahjongHomeView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Design.gold)
        }
    }
}
