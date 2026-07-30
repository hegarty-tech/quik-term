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

    /// Upsert, never delete-then-add: a delete followed by a failed add
    /// would leave the origin with no token at all and no way for the
    /// caller to know. Trying the add first and falling back to an update
    /// on `errSecDuplicateItem` means a failed write always leaves the
    /// previous token (if any) intact.
    public func setToken(_ token: String, for origin: String) {
        var attributes = baseQuery(origin)
        attributes[kSecValueData as String] = Data(token.utf8)
        attributes[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }
        guard addStatus == errSecDuplicateItem else {
            // Never log the token itself.
            NSLog("QuikTerm: keychain write failed for \(origin): \(addStatus)")
            return
        }
        let updateStatus = SecItemUpdate(
            baseQuery(origin) as CFDictionary,
            [kSecValueData as String: Data(token.utf8)] as CFDictionary)
        if updateStatus != errSecSuccess {
            // Never log the token itself.
            NSLog("QuikTerm: keychain update failed for \(origin): \(updateStatus)")
        }
    }

    public func removeToken(for origin: String) {
        SecItemDelete(baseQuery(origin) as CFDictionary)
    }
}

/// Test double for `PeerTokenStoring`. Not a production fallback: when the
/// Keychain is unavailable `KeychainPeerTokenStore` logs and reports no token,
/// which loads the bare origin (see the design's "Error handling").
public final class InMemoryPeerTokenStore: PeerTokenStoring {
    private var tokens: [String: String] = [:]

    public init() {}

    public func token(for origin: String) -> String? { tokens[origin] }
    public func setToken(_ token: String, for origin: String) { tokens[origin] = token }
    public func removeToken(for origin: String) { tokens[origin] = nil }
}
