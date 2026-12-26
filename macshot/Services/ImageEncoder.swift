import Cocoa
import UniformTypeIdentifiers
import ImageIO
import WebP

/// Shared image encoding with user-configurable format, quality, and resolution.
enum ImageEncoder {

    enum Format: String, CaseIterable, Sendable {
        case png = "png"
        case jpeg = "jpeg"
        case heic = "heic"
        case webp = "webp"
        case avif = "avif"

        nonisolated var fileExtension: String {
            switch self {
            case .png: return "png"
            case .jpeg: return "jpg"
            case .heic: return "heic"
            case .webp: return "webp"
            case .avif: return "avif"
            }
        }

        nonisolated var utType: UTType {
            switch self {
            case .png: return .png
            case .jpeg: return .jpeg
            case .heic: return .heic
            case .webp: return .webP
            case .avif: return UTType("public.avif") ?? .image
            }
        }

        nonisolated var hasQuality: Bool {
            switch self {
            case .png: return false
            case .jpeg, .heic, .webp, .avif: return true
            }
        }

        nonisolated var displayName: String {
            switch self {
            case .png: return "PNG"
            case .jpeg: return "JPEG"
            case .heic: return "HEIC"
            case .webp: return "WebP"
            case .avif: return "AVIF"
            }
        }
    }

    static var format: Format {
        if let raw = UserDefaults.standard.string(forKey: "imageFormat"),
           let fmt = Format(rawValue: raw),
           isFormatAvailable(fmt) {
            return fmt
        }
        return .png
    }

    /// Lossy quality 0.0–1.0 (used for JPEG, HEIC, WebP, and AVIF)
    static var quality: CGFloat {
        if let q = UserDefaults.standard.object(forKey: "imageQuality") as? Double {
            return q.isFinite ? CGFloat(max(0.1, min(1.0, q))) : 0.85
        }
        return 0.85
    }

    /// Whether to downscale Retina (2x) screenshots to standard (1x) resolution.
    static var downscaleRetina: Bool {
        UserDefaults.standard.bool(forKey: "downscaleRetina")
    }

    static var fileExtension: String { format.fileExtension }
    static var utType: UTType { format.utType }

    nonisolated static var availableFormats: [Format] {
        Format.allCases.filter { isFormatAvailable($0) }
    }

    nonisolated static func isFormatAvailable(_ format: Format) -> Bool {
        switch format {
        case .png, .jpeg, .heic, .webp:
            return true
        case .avif:
            // Native ImageIO AVIF encode support is OS-provided. Keep the UI and
            // saved default gated so older supported macOS versions never expose
            // a format that cannot be written.
            guard #available(macOS 13.0, *) else { return false }
            let identifiers = CGImageDestinationCopyTypeIdentifiers() as NSArray
            return identifiers.contains("public.avif")
        }
    }

    /// Owns immutable pixels and settings from the instant the user requests
    /// output. AppKit stays on the main actor; encoding can run on a worker.
    struct PreparedImage: Sendable {
        let image: HistoryImageSnapshot.Image
        let format: Format
        let quality: CGFloat
        let downscaleRetina: Bool

        @MainActor init(_ source: NSImage) throws {
            image = try HistoryImageSnapshot.Image(source)
            format = ImageEncoder.format
            quality = ImageEncoder.quality
            downscaleRetina = ImageEncoder.downscaleRetina
        }

        nonisolated func pixelsForEncoding() throws -> CGImage {
            let pixels = image.pixels
            guard downscaleRetina, Double(pixels.width) > image.pointSize.width,
                  Double(pixels.height) > image.pointSize.height else { return pixels }
            // Clamp before converting to Int; malformed point sizes must not
            // trap, overflow a row stride or allocate an enormous bitmap.
            let width = max(1, Int(min(Double(pixels.width), image.pointSize.width)))
            let height = max(1, Int(min(Double(pixels.height), image.pointSize.height)))
            return try HistoryImageSnapshot.Image.render(pixels, width: width, height: height)
        }

        nonisolated func encode() -> Data? {
            guard let pixels = try? pixelsForEncoding() else { return nil }
            return encode(pixels: pixels)
        }

        nonisolated func encode(pixels: CGImage) -> Data? {
            // JPEG is the only output format without alpha. Matte every
            // translucent pixel (a shadow on a clear beautify canvas, a
            // window's rounded corners) onto white instead of leaving the
            // result to the OS encoder, which has written black.
            let pixels = format == .jpeg ? ImageEncoder.compositeOverWhite(pixels) : pixels
            switch format {
            case .png: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.png", lossyQuality: nil)
            case .jpeg: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.jpeg", lossyQuality: quality)
            case .heic: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.heic", lossyQuality: quality)
            case .avif: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.avif", lossyQuality: quality)
            case .webp: return ImageEncoder.encodeWebP(cgImage: pixels, quality: quality)
            }
        }
    }

    static func encode(_ image: NSImage) -> Data? {
        (try? PreparedImage(image))?.encode()
    }

    /// Encode WebP via Swift-WebP (libwebp).
    /// Uses a raw RGBA buffer: the library's NSImage path has a bug
    /// (assumes RGB stride and logical size instead of pixel size).
    nonisolated private static func encodeWebP(cgImage srcImage: CGImage, quality: CGFloat) -> Data? {
        let w = srcImage.width
        let h = srcImage.height
        // WebP cannot exceed 16383 px per side; refuse before allocating.
        guard w > 0, h > 0, w <= webPMaximumDimension, h <= webPMaximumDimension else { return nil }
        let stride = w * 4
        let (byteCount, overflow) = stride.multipliedReportingOverflow(by: h)
        // Fallible allocation: a huge capture must fail the save, not the app.
        guard !overflow, let memory = calloc(byteCount, 1) else { return nil }
        defer { free(memory) }
        // CGContext only draws premultiplied RGBA, but libwebp expects straight
        // alpha: without undoing it, semi-transparent edges encode darker.
        let cs = srcImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: memory, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: stride,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(srcImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = memory.bindMemory(to: UInt8.self, capacity: byteCount)
        unpremultiplyRGBA(UnsafeMutableBufferPointer(start: pixels, count: byteCount))

        let config = WebPEncoderConfig.preset(.picture, quality: Float(quality * 100))
        return try? WebPEncoder().encode(RGBA: pixels, config: config, originWidth: w, originHeight: h, stride: stride)
    }

    nonisolated static let webPMaximumDimension = 16_383

    /// Converts premultiplied RGBA8 to straight alpha in place, rounding to nearest.
    nonisolated static func unpremultiplyRGBA(_ pixels: UnsafeMutableBufferPointer<UInt8>) {
        var index = 0
        while index + 3 < pixels.count {
            let alpha = Int(pixels[index + 3])
            if alpha > 0 && alpha < 255 {
                for channel in 0..<3 {
                    let value = (Int(pixels[index + channel]) * 255 + alpha / 2) / alpha
                    pixels[index + channel] = UInt8(min(255, value))
                }
            }
            index += 4
        }
    }

    /// Composite onto opaque white. JPEG stores no alpha, and unmatted
    /// transparent pixels can encode as black. Opaque images pass through.
    nonisolated static func compositeOverWhite(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return image }
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    /// Generic CGImageDestination encoder — embeds the source color profile.
    /// The CGImage already carries its display's ICC profile (e.g. Display P3).
    /// CGImageDestination embeds it automatically — no pixel conversion needed.
    nonisolated static func encodeWithCGImageDestination(cgImage: CGImage, type: String, lossyQuality: CGFloat?) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, type as CFString, 1, nil) else { return nil }

        var properties: [String: Any] = [:]
        if let q = lossyQuality {
            properties[kCGImageDestinationLossyCompressionQuality as String] = q
        }

        CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    // MARK: - Clipboard

    private static let clipboardGenerationLock = NSLock()
    private static var clipboardGeneration = 0

    /// No file URL: it points into our sandbox, which Teams/RDP/web apps prefer but can't read (#309, #393).
    /// Opt-in: also offer the configured format (e.g. AVIF) to apps that read it (#373).
    static var clipboardIncludesImageFormat: Bool {
        UserDefaults.standard.bool(forKey: "clipboardIncludesImageFormat")
    }

    static func copyToClipboard(
        _ image: NSImage, pasteboard: NSPasteboard = .general,
        verifyAfter: DispatchTimeInterval? = nil,
        shouldWrite: @escaping @MainActor () -> Bool = { true },
        completion: (@MainActor (Bool) -> Void)? = nil
    ) {
        let generation = beginClipboardCopy()
        let changeCount = pasteboard.changeCount
        let includeFormat = clipboardIncludesImageFormat
        guard let prepared = try? PreparedImage(image) else {
            completion?(false)
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let representations = clipboardRepresentations(for: prepared, includeConfiguredFormat: includeFormat)
            DispatchQueue.main.async {
                guard !representations.isEmpty, shouldWrite(),
                      isCurrentClipboardCopy(generation), pasteboard.changeCount == changeCount else {
                    completion?(false)
                    return
                }
                let copied = writeImagePasteboard(pasteboard, representations: representations)
                guard copied, let verifyAfter,
                      let png = representations.first(where: { $0.type == .png })?.data else {
                    completion?(copied)
                    return
                }

                // 划词工具可能在首次校验后恢复旧内容。发现变化时保留当前剪贴板。
                let writtenChangeCount = pasteboard.changeCount
                DispatchQueue.main.asyncAfter(deadline: .now() + verifyAfter) {
                    let stillCopied = shouldWrite() && isCurrentClipboardCopy(generation)
                        && pasteboard.data(forType: .png) == png
                        && pasteboard.changeCount == writtenChangeCount
                    completion?(stillCopied)
                }
            }
        }
    }

    /// Pasteboard flavors in preference order. PNG and TIFF are always present
    /// so apps that only read those (Teams, browsers, RDP) keep working; the
    /// configured format goes first when opted in so apps that read it get the
    /// smaller file. Returns nothing only if PNG encoding fails.
    nonisolated static func clipboardRepresentations(for prepared: PreparedImage,
                                                     includeConfiguredFormat: Bool) -> [(type: NSPasteboard.PasteboardType, data: Data)] {
        guard let pixels = try? prepared.pixelsForEncoding(),
              let pngData = encodeWithCGImageDestination(cgImage: pixels, type: "public.png", lossyQuality: nil) else {
            return []
        }
        var representations: [(type: NSPasteboard.PasteboardType, data: Data)] = []
        if includeConfiguredFormat, prepared.format != .png,
           let data = prepared.encode(pixels: pixels) {
            representations.append((NSPasteboard.PasteboardType(prepared.format.utType.identifier), data))
        }
        representations.append((.png, pngData))
        if let tiffData = encodeWithCGImageDestination(cgImage: pixels, type: "public.tiff", lossyQuality: nil) {
            representations.append((.tiff, tiffData))
        }
        return representations
    }

    private static func beginClipboardCopy() -> Int {
        clipboardGenerationLock.lock()
        defer { clipboardGenerationLock.unlock() }
        clipboardGeneration += 1
        return clipboardGeneration
    }

    private static func isCurrentClipboardCopy(_ generation: Int) -> Bool {
        clipboardGenerationLock.lock()
        defer { clipboardGenerationLock.unlock() }
        return generation == clipboardGeneration
    }

    @discardableResult
    static func writeImagePasteboard(
        _ pasteboard: NSPasteboard,
        representations: [(type: NSPasteboard.PasteboardType, data: Data)]
    ) -> Bool {
        guard let png = representations.first(where: { $0.type == .png })?.data, !png.isEmpty else { return false }
        let item = NSPasteboardItem()
        for (type, data) in representations {
            guard item.setData(data, forType: type) else { return false }
        }

        // 先准备完整的图片，再作为同一个条目发布，避免读到只有格式声明的截图。
        let changeCount = pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { return false }
        return pasteboard.data(forType: .png) == png && pasteboard.changeCount == changeCount
    }
}
