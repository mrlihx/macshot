import CryptoKit
import Foundation

typealias TranslationCredentials = KeychainCredentials

extension KeychainCredentials {
    static func load(for provider: TranslationProvider) throws -> Self? {
        try load(service: "translation", account: provider.rawValue)
    }

    static func save(_ credentials: Self?, for provider: TranslationProvider) throws {
        try save(credentials, service: "translation", account: provider.rawValue)
    }
}

enum CloudTranslation {
    private struct Piece {
        let index: Int
        let text: String
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static let baiduLimiter = BaiduRateLimiter()

    static func translate(
        _ texts: [String], target: String, provider: TranslationProvider
    ) async throws -> [String] {
        let isBaidu = provider == .baidu
        let batches = batches(for: texts, useBaiduLimits: isBaidu)
        guard !batches.isEmpty else { return texts }
        guard let credentials = try TranslationCredentials.load(for: provider) else {
            throw TranslationError.missingCredentials
        }

        var results = Array(repeating: [String](), count: texts.count)

        for batch in batches {
            let values = batch.map(\.text)
            let translations: [String]
            if isBaidu {
                translations = try await translateBaiduBatch(values) { query in
                    try await baiduLimiter.waitForSlot()
                    let request = baiduRequest(query, target: baiduLanguage(target),
                                               credentials: credentials, salt: UUID().uuidString)
                    return try await responseData(for: request)
                }
            } else {
                let language = ["zh-CN": "zh", "zh-TW": "zh-tw", "nb": "no", "hr": "hbs"][target] ?? target
                let request = try alibabaRequest(values, target: language, credentials: credentials)
                let data = try await responseData(for: request)
                translations = try alibabaResults(data, count: values.count)
            }

            for (piece, translation) in zip(batch, translations) {
                results[piece.index].append(translation)
            }
        }
        return zip(texts, results).map { original, pieces in
            pieces.isEmpty ? original : pieces.joined(separator: " ")
        }
    }

    private static func responseData(for request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw TranslationError.noData }
        guard (200..<300).contains(status) else { throw TranslationError.serviceCode(String(status)) }
        return data
    }

    static func translateBaiduBatch(_ texts: [String], send: (String) async throws -> Data) async throws -> [String] {
        let translations = try baiduResults(await send(texts.joined(separator: "\n")))
        if translations.count == texts.count { return translations }
        if texts.count == 1 { return [translations.joined(separator: "\n")] }

        // 实际响应可能把多段 OCR 文本合并。逐块重译，避免把译文贴到错误位置。
        var results: [String] = []
        for text in texts {
            let translated = try baiduResults(await send(text))
            results.append(translated.joined(separator: "\n"))
        }
        return results
    }

    private static func batches(for texts: [String], useBaiduLimits: Bool) -> [[Piece]] {
        // 百度用换行分段。先消除块内换行，避免服务端把一个 OCR 块拆成多个结果。
        // 按 UTF-8 字节限制百度请求，同时覆盖标准版的字符上限。
        let batchLimit = useBaiduLimits ? 1000 : 8000
        func length(_ text: String) -> Int {
            useBaiduLimits ? text.utf8.count : text.utf16.count
        }

        var batches: [[Piece]] = []
        var batch: [Piece] = []
        var batchLength = 0
        for (index, text) in texts.enumerated() {
            let normalized = (useBaiduLimits ? text.components(separatedBy: .newlines).joined(separator: " ") : text)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else { continue }

            var chunks = [normalized]
            if length(normalized) > 1000 {
                chunks = []
                var chunk = ""
                var chunkLength = 0
                for scalar in normalized.unicodeScalars {
                    let value = String(scalar)
                    let size = length(value)
                    if chunkLength + size > 1000 {
                        chunks.append(chunk)
                        chunk = ""
                        chunkLength = 0
                    }
                    chunk.unicodeScalars.append(scalar)
                    chunkLength += size
                }
                chunks.append(chunk)
            }

            for text in chunks {
                let size = length(text)
                let separator = useBaiduLimits && !batch.isEmpty ? 1 : 0
                if batch.count == 50 || batchLength + separator + size > batchLimit {
                    batches.append(batch)
                    batch = []
                    batchLength = 0
                }
                if useBaiduLimits && !batch.isEmpty { batchLength += 1 }
                batch.append(Piece(index: index, text: text))
                batchLength += size
            }
        }
        if !batch.isEmpty { batches.append(batch) }
        return batches
    }

    private static func baiduLanguage(_ target: String) -> String {
        let codes = [
            "zh-CN": "zh", "zh-TW": "cht", "ja": "jp", "ko": "kor", "fr": "fra",
            "es": "spa", "ar": "ara", "bg": "bul", "da": "dan", "fi": "fin",
            "nb": "nob", "ro": "rom", "hr": "hrv", "uk": "ukr", "sv": "swe", "vi": "vie"
        ]
        return codes[target] ?? target
    }

    static func baiduRequest(_ text: String, target: String, credentials: TranslationCredentials, salt: String) -> URLRequest {
        let input = Data((credentials.id + text + salt + credentials.secret).utf8)
        let sign = hex(Insecure.MD5.hash(data: input))
        var request = URLRequest(url: URL(string: "https://fanyi-api.baidu.com/api/trans/vip/translate")!, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form([
            "q": text, "from": "auto", "to": target, "appid": credentials.id, "salt": salt, "sign": sign
        ])
        return request
    }

    static func alibabaRequest(
        _ texts: [String], target: String, credentials: TranslationCredentials,
        timestamp: String = ISO8601DateFormatter().string(from: Date()), nonce: String = UUID().uuidString
    ) throws -> URLRequest {
        let host = "mt.cn-hangzhou.aliyuncs.com"
        let source = Dictionary(uniqueKeysWithValues: texts.enumerated().map { (String($0.offset), $0.element) })
        let sourceJSON = try JSONSerialization.data(withJSONObject: source, options: .sortedKeys)
        let body = form([
            "ApiType": "translate_standard", "FormatType": "text", "Scene": "general",
            "SourceLanguage": "auto", "SourceText": String(decoding: sourceJSON, as: UTF8.self), "TargetLanguage": target
        ])

        let bodyHash = hex(SHA256.hash(data: body))
        let headers = [
            "content-type": "application/x-www-form-urlencoded",
            "host": host,
            "x-acs-action": "GetBatchTranslate",
            "x-acs-content-sha256": bodyHash,
            "x-acs-date": timestamp,
            "x-acs-signature-nonce": nonce,
            "x-acs-version": "2018-10-12"
        ]
        let names = headers.keys.sorted()
        let signedHeaders = names.joined(separator: ";")
        let canonicalHeaders = names.map { "\($0):\(headers[$0]!)\n" }.joined()
        let canonicalRequest = ["POST", "/", "", canonicalHeaders, signedHeaders, bodyHash].joined(separator: "\n")
        let algorithm = "ACS3-HMAC-SHA256"
        let toSign = Data((algorithm + "\n" + hex(SHA256.hash(data: Data(canonicalRequest.utf8)))).utf8)
        let key = SymmetricKey(data: Data(credentials.secret.utf8))
        let signature = hex(HMAC<SHA256>.authenticationCode(for: toSign, using: key))

        var request = URLRequest(url: URL(string: "https://\(host)/")!, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = body
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("\(algorithm) Credential=\(credentials.id),SignedHeaders=\(signedHeaders),Signature=\(signature)",
                         forHTTPHeaderField: "Authorization")
        return request
    }

    private struct BaiduResponse: Decodable {
        struct Entry: Decodable { let dst: String }
        let error_code: String?
        let trans_result: [Entry]?
    }

    private static func baiduResults(_ data: Data) throws -> [String] {
        let response = try JSONDecoder().decode(BaiduResponse.self, from: data)
        if let code = response.error_code, code != "52000" { throw TranslationError.serviceCode(code) }
        guard let entries = response.trans_result else { throw TranslationError.parseError }
        guard !entries.isEmpty else { throw TranslationError.emptyResult }
        return entries.map(\.dst)
    }

    private struct AlibabaResponse: Decodable {
        struct Entry: Decodable {
            let code: String
            let index: String
            let translated: String?
        }
        let code: String
        let translations: [Entry]?

        private enum CodingKeys: String, CodingKey {
            case code = "Code"
            case translations = "TranslatedList"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            // 接口文档写的是整数，线上成功响应实际也会返回字符串。
            if let value = try? values.decode(String.self, forKey: .code) {
                code = value
            } else {
                code = String(try values.decode(Int.self, forKey: .code))
            }
            translations = try values.decodeIfPresent([Entry].self, forKey: .translations)
        }
    }

    static func alibabaResults(_ data: Data, count: Int) throws -> [String] {
        let response = try JSONDecoder().decode(AlibabaResponse.self, from: data)
        guard response.code == "200" else { throw TranslationError.serviceCode(response.code) }
        guard let entries = response.translations, entries.count == count else { throw TranslationError.parseError }
        var results = Array<String?>(repeating: nil, count: count)
        for entry in entries {
            guard entry.code == "200" else { throw TranslationError.serviceCode(entry.code) }
            guard let index = Int(entry.index), results.indices.contains(index), results[index] == nil,
                  let translation = entry.translated else { throw TranslationError.parseError }
            results[index] = translation
        }
        return results.compactMap { $0 }
    }

    private static func form(_ parameters: [String: String]) -> Data {
        let fields = parameters.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + value.addingPercentEncoding(withAllowedCharacters: unreserved)!
        }
        return Data(fields.joined(separator: "&").utf8)
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

private actor BaiduRateLimiter {
    private var nextRequest: UInt64 = 0

    func waitForSlot() async throws {
        let now = DispatchTime.now().uptimeNanoseconds
        let slot = max(now, nextRequest)
        nextRequest = slot + 1_000_000_000
        if slot > now { try await Task.sleep(nanoseconds: slot - now) }
    }
}
