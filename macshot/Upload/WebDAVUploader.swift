#if !OFFLINE
import Cocoa
import UniformTypeIdentifiers

enum WebDAVUploader {
    static let directoryKey = "webdavDirectoryURL"
    static let publicURLKey = "webdavPublicURL"
    private static let credentialService = "uploads"
    private static let credentialAccount = "webdav"

    static func credentials() throws -> KeychainCredentials? {
        try KeychainCredentials.load(service: credentialService, account: credentialAccount)
    }

    static func saveCredentials(_ credentials: KeychainCredentials?) throws {
        try KeychainCredentials.save(credentials, service: credentialService, account: credentialAccount)
    }

    struct Destination {
        let directory: URL
        let publicDirectory: URL?

        init(directory: String, publicDirectory: String) throws {
            self.directory = try Self.parseDirectory(directory)
            self.publicDirectory = publicDirectory.isEmpty ? nil : try Self.parseDirectory(publicDirectory)
        }

        private static func parseDirectory(_ value: String) throws -> URL {
            guard let parts = URLComponents(string: value),
                  let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
                  parts.query == nil, parts.fragment == nil, let url = parts.url else {
                throw URLError(.badURL)
            }
            return url
        }

        func request(filename: String, contentType: String, credentials: KeychainCredentials?) -> URLRequest {
            var request = URLRequest(url: directory.appendingPathComponent(filename), timeoutInterval: 60)
            request.httpMethod = "PUT"
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            // 同名文件由服务器返回 412，避免上传时覆盖远端已有文件。
            request.setValue("*", forHTTPHeaderField: "If-None-Match")
            if let credentials {
                let token = Data("\(credentials.id):\(credentials.secret)".utf8).base64EncodedString()
                request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
            }
            return request
        }

        func link(for filename: String) -> String {
            (publicDirectory ?? directory).appendingPathComponent(filename).absoluteString
        }
    }

    struct Configuration {
        let destination: Destination
        let credentials: KeychainCredentials?
    }

    static func configuration() throws -> Configuration {
        let defaults = UserDefaults.standard
        let destination = try Destination(directory: defaults.string(forKey: directoryKey) ?? "",
                                          publicDirectory: defaults.string(forKey: publicURLKey) ?? "")
        return Configuration(destination: destination, credentials: try credentials())
    }

    static func uploadImage(_ image: NSImage, progress: (@MainActor @Sendable (Double) -> Void)? = nil,
                            completion: @escaping (Result<String, Error>) -> Void) {
        do {
            let configuration = try configuration()
            let pixels = try HistoryImageSnapshot.Image(image)
            let template = UserDefaults.standard.string(forKey: FilenameFormatter.userDefaultsKey) ?? FilenameFormatter.defaultTemplate
            upload(.image(pixels), filename: FilenameFormatter.format(template: template) + ".png",
                   contentType: "image/png", configuration: configuration, progress: progress, completion: completion)
        } catch {
            completion(.failure(error))
        }
    }

    static func uploadVideo(url: URL, configuration: Configuration, progress: (@MainActor @Sendable (Double) -> Void)? = nil,
                            completion: @escaping (Result<String, Error>) -> Void) {
        let contentType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        upload(.file(url), filename: url.lastPathComponent, contentType: contentType, configuration: configuration,
               progress: progress, completion: completion)
    }

    private static func upload(_ payload: UploadPayload, filename: String, contentType: String,
                               configuration: Configuration, progress: (@MainActor @Sendable (Double) -> Void)?,
                               completion: @escaping (Result<String, Error>) -> Void) {
        let destination = configuration.destination
        let request = destination.request(filename: filename, contentType: contentType, credentials: configuration.credentials)
        UploadJob.start(filename: filename, operation: {
            let body = try await MediaExportIO.perform { try PreparedUploadBody(payload: payload) }
            var uploadRequest = request
            uploadRequest.setValue(String(body.byteCount), forHTTPHeaderField: "Content-Length")
            let (_, response) = try await UploadTransport.upload(session: .shared, request: uploadRequest, body: body,
                                                                  progress: progress, followsRedirects: false)
            guard (200..<300).contains(response.statusCode) else {
                throw NSError(domain: "WebDAV", code: response.statusCode, userInfo: [
                    NSLocalizedDescriptionKey: "WebDAV HTTP \(response.statusCode): \(HTTPURLResponse.localizedString(forStatusCode: response.statusCode))"
                ])
            }
            let link = destination.link(for: filename)
            UploadHistory.record(.init(provider: .webdav, link: link, deleteURL: nil))
            return link
        }, completion: completion)
    }
}
#endif
