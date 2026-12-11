import CryptoKit
import Foundation

struct LocalCredentials: Codable {
    enum Store: String {
        case translation = "translation-credentials"
        case uploads = "upload-credentials"
    }

    let id: String
    let secret: String

    private static func fileURL(store: Store, account: String) throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
                                                  in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        return support.appendingPathComponent("macshot/" + store.rawValue, isDirectory: true)
            .appendingPathComponent(account + ".enc")
    }

    static func load(store: Store, account: String) throws -> Self? {
        let url = try fileURL(store: store, account: account)
        let encrypted: Data
        do {
            encrypted = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }

        let key = try encryptionKey(in: url.deletingLastPathComponent(), createIfMissing: false)
        let box = try AES.GCM.SealedBox(combined: encrypted)
        let data = try AES.GCM.open(box, using: key, authenticating: Data(account.utf8))
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func save(_ credentials: Self?, store: Store, account: String) throws {
        let url = try fileURL(store: store, account: account)
        let fm = FileManager.default
        guard let credentials else {
            do {
                try fm.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                return
            }
            return
        }

        let folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let key = try encryptionKey(in: folder, createIfMissing: true)
        let data = try JSONEncoder().encode(credentials)
        let box = try AES.GCM.seal(data, using: key, authenticating: Data(account.utf8))
        guard let encrypted = box.combined else { throw CocoaError(.fileWriteUnknown) }
        try encrypted.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func encryptionKey(in folder: URL, createIfMissing: Bool) throws -> SymmetricKey {
        let url = folder.appendingPathComponent("key")
        do {
            return SymmetricKey(data: try Data(contentsOf: url))
        } catch let error as CocoaError where createIfMissing && error.code == .fileReadNoSuchFile {
            // 每个应用容器生成自己的密钥，避免不同安装共用同一把钥匙。
            let key = SymmetricKey(size: .bits256)
            try key.withUnsafeBytes { try Data($0).write(to: url, options: .atomic) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return key
        }
    }
}
