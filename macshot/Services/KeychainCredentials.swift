import Foundation
import Security

struct KeychainCredentials: Codable {
    let id: String
    let secret: String

    private static func keychainItem(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "macshot") + "." + service,
            kSecAttrAccount as String: account
        ]
    }

    static func load(service: String, account: String) throws -> Self? {
        var query = keychainItem(service: service, account: account)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try checkKeychain(status)
        guard let data = result as? Data else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func save(_ credentials: Self?, service: String, account: String) throws {
        let query = keychainItem(service: service, account: account)
        guard let credentials else {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecItemNotFound { try checkKeychain(status) }
            return
        }

        let attributes = [kSecValueData as String: try JSONEncoder().encode(credentials)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            try checkKeychain(SecItemAdd(query.merging(attributes) { _, data in data } as CFDictionary, nil))
        } else {
            try checkKeychain(status)
        }
    }

    private static func checkKeychain(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
