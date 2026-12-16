//
//  Keychain.swift
//  YouTubeSDK
//
//  Created by Aarav Gupta on 30/12/25.
//

import Foundation
#if canImport(Security)
import Security
#endif

public enum Keychain {
    /// A namespace for your app so keys don't collide with other apps
    private static let serviceName = "aaravgupta.youtubesdk.security"

    /// Saves a string to the Keychain.
    /// - Parameters:
    ///   - value: The string to save (e.g., the cookie string).
    ///   - key: A unique identifier (e.g., "youtube_cookies").
    public static func save(_ value: String, key: String) {
#if canImport(Security)
        guard let data = value.data(using: .utf8) else { return }

        // 1. Create a query to identify the item
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
        ]

        // 2. Delete any existing item with this key (simplest update strategy)
        SecItemDelete(query as CFDictionary)

        // 3. Add the new item
        let status = SecItemAdd(query as CFDictionary, nil)

        if status != errSecSuccess {
            YouTubeLog.debug(" Keychain Save Error: \(status)")
        }
#else
        update { $0[key] = value }
#endif
    }

    /// Retrieves a string from the Keychain.
    public static func load(key: String) -> String? {
#if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true, // We want the data back
            kSecMatchLimit as String: kSecMatchLimitOne, // We only want one result
        ]

        var dataTypeRef: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &dataTypeRef)

        if status == errSecSuccess {
            if let data = dataTypeRef as? Data {
                return String(data: data, encoding: .utf8)
            }
        }
        return nil
#else
        return lock.withLock { read()[key] }
#endif
    }

    /// Deletes an item from the Keychain.
    public static func delete(key: String) {
#if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: key,
        ]

        SecItemDelete(query as CFDictionary)
#else
        update { $0[key] = nil }
#endif
    }

#if !canImport(Security)
    // No Keychain (Android, Linux): one private JSON file in Application Support, the app's
    // own files. corelibs UserDefaults never reaches disk on Android, so it can't be used.
    // ponytail: plain file, as private as the app sandbox; encrypt if that stops being enough.
    private static let lock = NSLock()
    private static var file: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("\(serviceName).json")
    }

    private static func read() -> [String: String] {
        guard let file, let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private static func update(_ change: (inout [String: String]) -> Void) {
        lock.withLock {
            guard let file else { return }
            var items = read()
            change(&items)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(items).write(to: file, options: .atomic)
        }
    }
#endif
}
