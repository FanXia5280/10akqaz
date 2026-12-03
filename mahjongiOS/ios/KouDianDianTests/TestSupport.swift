import Foundation
import XCTest
@testable import KouDianDian

@MainActor
func withIsolatedDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let suite = "KouDianDianTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    try body(defaults)
}

@MainActor
func withIsolatedStore(_ body: (MahjongStore) throws -> Void) throws {
    // Detect app-host resource misconfiguration before MahjongStore's fatalError.
    _ = try XCTUnwrap(bundledCoreURL(), "The app host must bundle MahjongCore.js")
    try withIsolatedDefaults { defaults in
        try body(MahjongStore(defaults: defaults))
    }
}

func bundledCoreURL() -> URL? {
    MahjongCore.bundledCoreURL()
}
