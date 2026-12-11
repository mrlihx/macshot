#if !OFFLINE
import Foundation

enum UploadProvider: String, CaseIterable, Codable {
    case imgbb
    case gdrive
    case s3
    case webdav

    static var current: Self {
        get {
            UserDefaults.standard.string(forKey: "uploadProvider").flatMap(Self.init(rawValue:)) ?? .imgbb
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "uploadProvider")
        }
    }

    var name: String {
        switch self {
        case .imgbb: return "imgbb"
        case .gdrive: return L("Google Drive")
        case .s3: return "S3"
        case .webdav: return "WebDAV"
        }
    }

    var settingsTitle: String {
        switch self {
        case .imgbb: return L("imgbb (images only)")
        case .gdrive: return L("Google Drive (images + videos)")
        case .s3: return L("S3-Compatible (images + videos)")
        case .webdav: return "WebDAV"
        }
    }
}
#endif
