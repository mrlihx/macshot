import Cocoa
import XCTest

final class CloudTranslationTests: XCTestCase {
    @MainActor
    func testDefaultTargetIsSimplifiedChineseAndRetainsExplicitSelection() {
        withDefaults(["translateTargetLang": nil]) {
            XCTAssertEqual(TranslationService.targetLanguage, "zh-CN")
            TranslationService.targetLanguage = "ja"
            XCTAssertEqual(TranslationService.targetLanguage, "ja")
        }
    }

    @MainActor
    func testTranslatedGlyphsFillTheOCRLineHeight() throws {
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 200, height: 24, bitsPerComponent: 8,
            bytesPerRow: 800, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let annotation = Annotation(tool: .translateOverlay,
            startPoint: CGPoint(x: 0, y: 3), endPoint: CGPoint(x: 200, y: 21),
            color: .black, strokeWidth: 0)
        annotation.text = "MacShot 4.5.1"
        annotation.fontSize = 22

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        annotation.draw(in: NSGraphicsContext(cgContext: canvas, flipped: false))
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(canvas.makeImage()))
        let inkRows = (0..<24).filter { y in
            (0..<200).contains { x in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return color.alphaComponent > 0.8 && color.redComponent > 0.5
            }
        }
        let first = try XCTUnwrap(inkRows.first)
        let last = try XCTUnwrap(inkRows.last)
        XCTAssertGreaterThanOrEqual(last - first + 1, 12)
        XCTAssertLessThanOrEqual(last - first + 1, 18)
    }

    func testAlibabaBatchUsesResponseIDsInsteadOfResponseOrder() throws {
        let data = Data("""
        {"Code":"200","TranslatedList":[
            {"code":"200","index":"1","translated":"第二"},
            {"code":"200","index":"0","translated":"第一"}
        ]}
        """.utf8)
        XCTAssertEqual(try CloudTranslation.alibabaResults(data, count: 2), ["第一", "第二"])
        XCTAssertThrowsError(try CloudTranslation.alibabaResults(data, count: 3))
    }

    func testBaiduBatchKeepsParagraphPositions() async throws {
        let data = Data("""
        {"trans_result":[{"src":"first","dst":"第一"},{"src":"second","dst":"第二"}]}
        """.utf8)
        var requests: [String] = []
        let results = try await CloudTranslation.translateBaiduBatch(["first", "second"]) { query in
            requests.append(query)
            return data
        }
        XCTAssertEqual(requests, ["first\nsecond"])
        XCTAssertEqual(results, ["第一", "第二"])
    }

    func testAlibabaAcceptsTheDocumentedNumericStatus() throws {
        let data = Data("""
        {"Code":200,"TranslatedList":[{"code":"200","index":"0","translated":"你好"}]}
        """.utf8)
        XCTAssertEqual(try CloudTranslation.alibabaResults(data, count: 1), ["你好"])
    }

    func testBaiduFallsBackToIndividualRequestsWhenTheServiceCombinesBlocks() async throws {
        let texts = ["Hello", "123", "中文"]
        var requests: [String] = []
        let results = try await CloudTranslation.translateBaiduBatch(texts) { query in
            requests.append(query)
            let translation = ["Hello": "你好", "123": "123", "中文": "中文"][query] ?? "合并结果"
            return try JSONSerialization.data(withJSONObject: ["trans_result": [["src": query, "dst": translation]]])
        }
        XCTAssertEqual(requests, [texts.joined(separator: "\n")] + texts)
        XCTAssertEqual(results, ["你好", "123", "中文"])
    }

    func testBaiduSignsRawTextAndEncodesTheForm() throws {
        let credentials = TranslationCredentials(id: "test-id", secret: "test-secret")
        let request = CloudTranslation.baiduRequest("A+B & 中文", target: "zh", credentials: credentials, salt: "123")
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertEqual(String(decoding: body, as: UTF8.self),
            "appid=test-id&from=auto&q=A%2BB%20%26%20%E4%B8%AD%E6%96%87&salt=123&sign=4dee3bd4c507c77ca3c4423313b23f2c&to=zh")
    }

    func testAlibabaSignsTheGeneralEditionFormBody() throws {
        let credentials = TranslationCredentials(id: "test-id", secret: "test-secret")
        let request = try CloudTranslation.alibabaRequest(["A+B & 中文"], target: "zh", credentials: credentials,
                                                          timestamp: "2026-01-02T03:04:05Z", nonce: "nonce")
        XCTAssertEqual(request.url?.host, "mt.cn-hangzhou.aliyuncs.com")
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertEqual(String(decoding: body, as: UTF8.self),
            "ApiType=translate_standard&FormatType=text&Scene=general&SourceLanguage=auto&SourceText=%7B%220%22%3A%22A%2BB%20%26%20%E4%B8%AD%E6%96%87%22%7D&TargetLanguage=zh")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
            "ACS3-HMAC-SHA256 Credential=test-id,SignedHeaders=content-type;host;x-acs-action;x-acs-content-sha256;x-acs-date;x-acs-signature-nonce;x-acs-version,Signature=13088e2f1f7729561589e927b8ae38d0424860aaf460a9445149d09e01dd463c")
    }
}
