//
//  KeychainStore.swift
//  Car kareoke
//
//  Lightweight Keychain wrapper for storing Spotify OAuth tokens, Client ID,
//  and optional Musixmatch API keys securely instead of plaintext UserDefaults.
//

import Foundation
import Security

public nonisolated enum KeychainStore {
    private static let service = "patricios.Car-kareoke.credentials"

    public enum Key: String, Sendable {
        case spotifyClientID = "spotify.client_id"
        case spotifyAccessToken = "spotify.access_token"
        case spotifyRefreshToken = "spotify.refresh_token"
        case spotifyTokenExpiry = "spotify.token_expiry"
        case musixmatchAPIKey = "musixmatch.api_key"
    }

    @discardableResult
    public static func save(_ value: String, for key: Key) -> OSStatus {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return delete(key)
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(newItem as CFDictionary, nil)
        }
        return status
    }

    public static func load(_ key: Key) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func delete(_ key: Key) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue
        ]
        return SecItemDelete(query as CFDictionary)
    }
}
