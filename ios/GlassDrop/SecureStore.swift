import Foundation
import Security

/// Credentials never go to UserDefaults, logs, URLs, or the Documents directory.
enum SecureStore {
    private static let service = "com.glassdrop.pairing.v1"
    private static let account = "paired-computer"

    static func load() throws -> PairedComputer? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        let computer = try JSONDecoder().decode(PairedComputer.self, from: data)
        guard computer.certificateSHA256.count == 64,
              computer.certificateSHA256.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              computer.token.count == 64, computer.token.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              !computer.id.isEmpty else { throw GlassError.badResponse }
        _ = try Endpoint(host: computer.host, port: computer.port)
        return computer
    }

    static func save(_ computer: PairedComputer) throws {
        let data = try JSONEncoder().encode(computer)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(add as CFDictionary, nil)
            guard status == errSecSuccess else { throw KeychainError(status: status) }
        } else if update != errSecSuccess { throw KeychainError(status: update) }
    }

    static func clear() throws {
        let status = SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "无法保存安全配对信息（Keychain \(status)）。请解锁 iPhone 后重试。" }
    }
}
