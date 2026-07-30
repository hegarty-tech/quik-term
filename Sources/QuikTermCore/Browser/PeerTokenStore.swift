import Foundation
import Security

/// Where another QuikTerm's auth token lives. A protocol so the browser tab
/// and its tests do not need a real Keychain.
public protocol PeerTokenStoring: AnyObject {
    func token(for origin: String) -> String?
    func setToken(_ token: String, for origin: String)
    func removeToken(for origin: String)
}

/// The real thing: one generic-password item per origin.
///
/// `ThisDeviceOnly` is the same instinct as the `readToken` comment in
/// protocol.js -- a token that syncs is a token that leaks to devices the
/// user was not thinking about. `AfterFirstUnlock` so a bookmark opened after
/// a reboot-and-login still works without a prompt.
public final class KeychainPeerTokenStore: PeerTokenStoring {
    private let service: String

    public init(service: String = "com.hegartytech.quikterm.peer-token") {
        self.service = service
    }

    private func baseQuery(_ origin: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: origin]
    }

    public func token(for origin: String) -> String? {
        var query = baseQuery(origin)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setToken(_ token: String, for origin: String) {
        removeToken(for: origin)
        var attributes = baseQuery(origin)
        attributes[kSecValueData as String] = Data(token.utf8)
        attributes[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status != errSecSuccess {
            // Never log the token itself.
            NSLog("QuikTerm: keychain write failed for \(origin): \(status)")
        }
    }

    public func removeToken(for origin: String) {
        SecItemDelete(baseQuery(origin) as CFDictionary)
    }
}

/// Test double, and the fallback if the Keychain is unavailable.
public final class InMemoryPeerTokenStore: PeerTokenStoring {
    private var tokens: [String: String] = [:]

    public init() {}

    public func token(for origin: String) -> String? { tokens[origin] }
    public func setToken(_ token: String, for origin: String) { tokens[origin] = token }
    public func removeToken(for origin: String) { tokens[origin] = nil }
}
