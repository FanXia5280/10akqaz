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

    private static let sharingService = "com.glassdrop.pairing.share.v1"
    private static let sharingLock = NSLock()
    private static let sharingSetupHint = "首次更新后，请先打开 GlassDrop 主 App，成功连接电脑一次，再返回分享。"

    /// Publish only after the main app has successfully authenticated this computer.
    /// On iOS, the selected App Group is itself a Keychain access group.
    static func saveForSharing(_ computer: PairedComputer) throws {
        try sharingLock.withLock {
            let group = try sharingGroupIdentifier()
            do {
                try validateForSharing(computer)
                let data: Data
                do { data = try JSONEncoder().encode(computer) }
                catch { throw SharingError.invalidCredentials("记录无法编码") }

                let query = sharingQuery(group: group)
                let attributes: [String: Any] = [
                    kSecValueData as String: data,
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                    kSecAttrSynchronizable as String: false
                ]
                var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
                if status == errSecItemNotFound {
                    var add = query
                    add.merge(attributes) { _, new in new }
                    status = SecItemAdd(add as CFDictionary, nil)
                    if status == errSecDuplicateItem {
                        // Another publication may have created the fixed account meanwhile.
                        status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
                    }
                }
                guard status == errSecSuccess else {
                    throw SharingError.keychain(operation: "发布", status: status)
                }
            } catch {
                // A failed replacement must not quietly leave an old address/pairing usable.
                let status = SecItemDelete(groupDeletionQuery(service: sharingService, group: group) as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw SharingError.publicationFailed(reason: error.localizedDescription, cleanupStatus: status)
                }
                throw error
            }
        }
    }

    /// nil means no shared record has been published; callers show SharingError.notPublished.
    /// Never read the main app's private service or query a default access group here.
    static func loadForSharing() throws -> PairedComputer? {
        let group = try sharingGroupIdentifier()
        var query = sharingQuery(group: group)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw SharingError.keychain(operation: "读取", status: status)
        }
        guard let data = item as? Data else { throw SharingError.invalidCredentials("记录内容缺失") }
        let computer: PairedComputer
        do { computer = try JSONDecoder().decode(PairedComputer.self, from: data) }
        catch { throw SharingError.invalidCredentials("记录无法解析") }
        try validateForSharing(computer)
        return computer
    }

    static func clear() throws {
        try sharingLock.withLock {
            let activeGroup = AppGroupInbox.activeGroupIdentifier
            let sharingFailures = clearCandidateItems(service: sharingService, activeGroup: activeGroup)
            // Leave private credentials available for retry until shared revocation succeeds.
            guard sharingFailures.isEmpty else { throw SharingError.cleanupFailed(sharingFailures) }

            // Older installations may have stored the original service in an App Group.
            let legacyFailures = clearCandidateItems(service: service, activeGroup: activeGroup)
            guard legacyFailures.isEmpty else { throw SharingError.cleanupFailed(legacyFailures) }
            let status = SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
            ] as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw SharingError.cleanupFailed(["主 App 私有配对信息（Keychain \(status)）"])
            }
        }
    }

    private static func sharingGroupIdentifier() throws -> String {
        guard let group = AppGroupInbox.activeGroupIdentifier, !group.isEmpty,
              AppGroupInbox.groupIdentifiers.contains(group) else { throw SharingError.appGroupUnavailable }
        return group
    }

    private static func sharingQuery(group: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: sharingService,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: group,
            kSecAttrSynchronizable as String: false
        ]
    }

    private static func groupDeletionQuery(service: String, group: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: group,
            // Include any prior account or synchronizable version of our dedicated service.
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ]
    }

    private static func clearCandidateItems(service: String, activeGroup: String?) -> [String] {
        var failures: [String] = []
        for group in AppGroupInbox.groupIdentifiers {
            guard !group.isEmpty else { failures.append("候选 App Group 为空"); continue }
            let status = SecItemDelete(groupDeletionQuery(service: service, group: group) as CFDictionary)
            if status == errSecSuccess || status == errSecItemNotFound { continue }
            // Most fallback groups are deliberately absent from the installed signature.
            // An entitlement failure for the selected group is an actual revocation failure.
            if status == errSecMissingEntitlement, group != activeGroup { continue }
            failures.append("App Group \(group) / \(service)（Keychain \(status)）")
        }
        return failures
    }

    private static func validateForSharing(_ computer: PairedComputer) throws {
        guard computer.certificateSHA256.count == 64,
              computer.certificateSHA256.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw SharingError.invalidCredentials("证书 SHA-256 指纹无效")
        }
        guard computer.token.count == 64,
              computer.token.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw SharingError.invalidCredentials("配对令牌无效")
        }
        guard !computer.id.isEmpty,
              computer.id == computer.id.trimmingCharacters(in: .whitespacesAndNewlines),
              !computer.id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw SharingError.invalidCredentials("电脑身份无效")
        }
        let endpoint: Endpoint
        do { endpoint = try Endpoint(host: computer.host, port: computer.port) }
        catch { throw SharingError.invalidCredentials("电脑局域网地址或端口无效") }
        guard endpoint.host == computer.host, endpoint.port == computer.port else {
            throw SharingError.invalidCredentials("电脑地址与端口记录不一致")
        }
    }

    enum SharingError: LocalizedError {
        case notPublished
        case appGroupUnavailable
        case invalidCredentials(String)
        case keychain(operation: String, status: OSStatus)
        case publicationFailed(reason: String, cleanupStatus: OSStatus)
        case cleanupFailed([String])

        var errorDescription: String? {
            switch self {
            case .notPublished:
                return "系统分享尚未获得安全配对信息。\(SecureStore.sharingSetupHint)"
            case .appGroupUnavailable:
                return "系统分享配对不可用：当前安装包没有可用的 App Group。请确认主 App 与分享扩展具有相同且有效的 App Group 签名授权。\(SecureStore.sharingSetupHint)"
            case .invalidCredentials(let reason):
                return "系统分享配对信息无效（\(reason)）。请打开更新后的 GlassDrop 主 App，重新连接电脑一次后再分享。"
            case .keychain(let operation, let status):
                if status == errSecMissingEntitlement {
                    return "无法\(operation)系统分享配对信息：当前安装包没有所选 App Group 的共享钥匙串授权（Keychain \(status)）。请确认主 App 与分享扩展具有相同且有效的 App Group 签名授权。\(SecureStore.sharingSetupHint)"
                }
                if status == errSecInteractionNotAllowed || status == errSecNotAvailable || status == errSecAuthFailed {
                    return "无法\(operation)系统分享配对信息：共享钥匙串当前不可访问（Keychain \(status)）。请先解锁 iPhone 后重试。\(SecureStore.sharingSetupHint)"
                }
                return "无法\(operation)系统分享配对信息（Keychain \(status)）。请解锁 iPhone 后重试。\(SecureStore.sharingSetupHint)"
            case .publicationFailed(let reason, let cleanupStatus):
                return "\(reason)\n旧的系统分享配对信息也未能撤回（Keychain \(cleanupStatus)）。请先解锁 iPhone 并检查 App Group 授权，在主 App 重新连接电脑后再分享。"
            case .cleanupFailed(let failures):
                return "安全配对信息未完全清理：\(failures.joined(separator: "；"))。请解锁 iPhone，并确认主 App 与分享扩展的 App Group 授权后重试。"
            }
        }
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "无法保存安全配对信息（Keychain \(status)）。请解锁 iPhone 后重试。" }
    }
}
