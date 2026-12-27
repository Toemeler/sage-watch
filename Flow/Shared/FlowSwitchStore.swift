import Foundation
import Security

/// The key to the switch, in the Keychain of this device and nowhere else: not in a backup, not in the cloud.
final class SwitchStore: @unchecked Sendable {
    static let shared = SwitchStore()

    private let lock = NSLock()
    private var read = false
    private var known: SwitchKey?
    private static let place: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "dev.sage.flow.switch", kSecAttrAccount: "switch"]

    /// nil: not set up. Read once, then remembered while the app runs.
    var key: SwitchKey? {
        lock.lock()
        defer { lock.unlock() }
        if !read {
            read = true
            var found: CFTypeRef?
            let ask = Self.place.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { a, _ in a }
            if SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let data = found as? Data {
                known = try? JSONDecoder().decode(SwitchKey.self, from: data)
            }
        }
        return known
    }

    /// false: this device did not take it. It then only counts until the app ends.
    @discardableResult
    func keep(_ key: SwitchKey?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if read, known == key { return true }
        read = true
        known = key
        SecItemDelete(Self.place as CFDictionary)
        guard let key, let data = try? JSONEncoder().encode(key) else { return key == nil }
        let new = Self.place.merging([kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { a, _ in a }
        return SecItemAdd(new as CFDictionary, nil) == errSecSuccess
    }

    /// between iPhone and watch
    static func pack(_ key: SwitchKey) -> Data? { try? JSONEncoder().encode(key) }
    static func unpack(_ data: Any?) -> SwitchKey? { (data as? Data).flatMap { try? JSONDecoder().decode(SwitchKey.self, from: $0) } }
}

extension FlowSwitchWay {
    /// the user's own switch
    static var mine: FlowSwitchWay { FlowSwitchWay(line: web, key: { SwitchStore.shared.key }) }
}
