#if !OFFLINE
import Foundation

@MainActor
enum UploadHistory {
    static let defaultsKey = "uploadHistory"
    static let didChange = Notification.Name("uploadHistoryDidChange")
    private static let legacyKey = "imgbbUploads"

    struct Entry: Codable, Equatable {
        let provider: UploadProvider
        let link: String
        let deleteURL: String?
    }

    static func entries(in defaults: UserDefaults = .standard) -> [Entry] {
        // 旧版 imgbb 记录没有日期，保持原来的顺序，显示在新版记录之后。
        let legacyRows = defaults.array(forKey: legacyKey) as? [[String: String]] ?? []
        let legacy = legacyRows.compactMap { row -> Entry? in
            guard let link = row["link"], !link.isEmpty else { return nil }
            return Entry(provider: .imgbb, link: link, deleteURL: row["deleteURL"])
        }
        return Array((legacy + storedEntries(in: defaults)).reversed())
    }

    static func record(_ entry: Entry, in defaults: UserDefaults = .standard) {
        var rows = storedEntries(in: defaults)
        rows.append(entry)
        guard let data = try? PropertyListEncoder().encode(rows) else { return }
        defaults.set(data, forKey: defaultsKey)
        NotificationCenter.default.post(name: didChange, object: defaults)
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
        defaults.removeObject(forKey: legacyKey)
        NotificationCenter.default.post(name: didChange, object: defaults)
    }

    private static func storedEntries(in defaults: UserDefaults) -> [Entry] {
        guard let data = defaults.data(forKey: defaultsKey) else { return [] }
        return (try? PropertyListDecoder().decode([Entry].self, from: data)) ?? []
    }
}
#endif
