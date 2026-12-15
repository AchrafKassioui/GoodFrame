/**
 
 # Images
 
 Written by GPT 6.1 Sol, GPT 6 Astra, and Opus 5.5.
 
 Achraf Kassioui
 Created 20 Oct 2026
 Updated 15 Dec 2026
 
 */
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import CoreImage

/// PNG keeps transparency. JPEG uses a background color and a quality setting.
struct ImageEncodingSettings: Equatable, Sendable, Codable {
    enum Format: String, CaseIterable, Sendable, Codable {
        case png = "PNG"
        case jpeg = "JPEG"
        var contentType: UTType { self == .png ? .png : .jpeg }
        var fileExtension: String { self == .png ? "png" : "jpg" }
    }
    
    var format: Format = .png
    var quality = 0.9
    var background = ImageBackground()
}

/// Fills transparent areas. Formats without transparency always use the color.
struct ImageBackground: Equatable, Sendable, Codable {
    var red = 1.0
    var green = 1.0
    var blue = 1.0
    /// PNG keeps transparent areas
    var transparent = true
    
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }
    var cgColor: CGColor { CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [red, green, blue, 1])! }
    
    init() {}
    
    init(_ color: NSColor) {
        let converted = color.usingColorSpace(.sRGB) ?? .white
        red = converted.redComponent
        green = converted.greenComponent
        blue = converted.blueComponent
        transparent = false
    }
    
    /// Edits saved before Transparent existed open as before.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        red = try values.decode(Double.self, forKey: .red)
        green = try values.decode(Double.self, forKey: .green)
        blue = try values.decode(Double.self, forKey: .blue)
        transparent = try values.decodeIfPresent(Bool.self, forKey: .transparent) ?? true
    }
}

/// The full-resolution image used by the crop canvas and export.
struct ImageSource: @unchecked Sendable {
    static let supportedTypes: [UTType] = [.png, .jpeg, .heic, .heif, .tiff]
    let image: CGImage
    let type: UTType
    let bytes: Int64
    let colorProfileName: String?
    /// The file's metadata dictionaries
    var properties: [CFString: Any] = [:]
    
    var isHDR: Bool {
        image.contentHeadroom > 1 || image.colorSpace.map { CGColorSpaceUsesITUR_2100TF($0) } == true
    }
    
    var hasTransparency: Bool {
        [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly].contains(image.alphaInfo)
    }
    
    var formatName: String {
        if type == .jpeg { return "JPEG" }
        if type == .png { return "PNG" }
        if type == .tiff { return "TIFF" }
        return type.preferredFilenameExtension?.uppercased() ?? "Image"
    }
    
    /// Apply the file's orientation so the crop fields match the upright image.
    static func load(_ url: URL) throws -> ImageSource {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
              supportedTypes.contains(where: { type.conforms(to: $0) }) else {
            throw ImageError.unsupported
        }
        guard CGImageSourceGetCount(source) == 1 else { throw ImageError.multipleImages }
        guard let original = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true, kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary) else {
            throw ImageError.unreadable
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let image: CGImage
        if orientation == 1 {
            image = original
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(original.width, original.height),
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let upright = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw ImageError.unreadable
            }
            image = upright
        }
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let embeddedProfile = properties?[kCGImagePropertyProfileName] as? String
        let colorProfile = embeddedProfile ?? original.colorSpace.flatMap { NSColorSpace(cgColorSpace: $0)?.localizedName }
        return ImageSource(image: image, type: type, bytes: Int64(bytes), colorProfileName: colorProfile, properties: properties ?? [:])
    }
}

/// Errors shown when an image or video frame cannot be read or exported.
enum ImageError: LocalizedError {
    case unsupported, multipleImages, unreadable, invalidCrop, encodingFailed, unreadableFrame
    
    var errorDescription: String? {
        switch self {
        case .unsupported: "Open a PNG, JPEG, HEIC, or TIFF image."
        case .multipleImages: "Animated images and images with multiple pages are not supported."
        case .unreadable: "This image could not be read."
        case .invalidCrop: "Choose output dimensions between 1 and 16384 pixels."
        case .encodingFailed: "The cropped image could not be exported."
        case .unreadableFrame: "This video frame could not be read."
        }
    }
}

/// Crop at the original pixel size and save the image, its color profile, and the given metadata.
enum ImageExporter {
    private static let imageContext = CIContext(options: [.cacheIntermediates: false])
    
    static func export(source: ImageSource, destination: URL, crop: CGRect, outputSize: CGSize, settings: ImageEncodingSettings, metadata: [CFString: Any]) throws {
        try Task.checkCancellation()
        let bounds = CGRect(x: 0, y: 0, width: source.image.width, height: source.image.height)
        let maximum = CGFloat(CropMargins.maximumDimension)
        guard crop.width >= 1, crop.height >= 1, crop == crop.integral, crop.width <= maximum, crop.height <= maximum,
              outputSize.width >= 1, outputSize.height >= 1, outputSize.width <= maximum, outputSize.height <= maximum else { throw ImageError.invalidCrop }
        /// HDR in half floats
        let format: CIFormat = source.isHDR ? .RGBAh : (source.image.bitsPerComponent > 8 ? .RGBA16 : .RGBA8)
        let colorSpace = source.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let cropped: CGImage
        if bounds.contains(crop), let image = source.image.cropping(to: crop) {
            cropped = image
        } else {
            /// Place the original pixels inside a larger transparent image.
            let outputBounds = CGRect(origin: .zero, size: crop.size)
            let original = CIImage(cgImage: source.image).transformed(by: CGAffineTransform(translationX: -crop.minX, y: crop.maxY - bounds.height))
            let clear = CIImage(color: .clear).cropped(to: outputBounds)
            let padded = original.composited(over: clear).cropped(to: outputBounds)
            guard let image = imageContext.createCGImage(padded, from: outputBounds, format: format, colorSpace: colorSpace) else { throw ImageError.encodingFailed }
            cropped = image
        }
        let sized: CGImage
        if outputSize != crop.size {
            /// Bilinear, halving first: Lanczos rings around alpha edges
            let outputBounds = CGRect(origin: .zero, size: outputSize)
            var resized = CIImage(cgImage: cropped).clampedToExtent().samplingLinear()
            var scaleX = outputSize.width / crop.width
            var scaleY = outputSize.height / crop.height
            while scaleX < 0.5 || scaleY < 0.5 {
                let halfX: CGFloat = scaleX < 0.5 ? 0.5 : 1
                let halfY: CGFloat = scaleY < 0.5 ? 0.5 : 1
                resized = resized.transformed(by: CGAffineTransform(scaleX: halfX, y: halfY))
                scaleX /= halfX
                scaleY /= halfY
            }
            resized = resized.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY)).cropped(to: outputBounds)
            guard let image = imageContext.createCGImage(resized, from: outputBounds, format: format, colorSpace: colorSpace) else { throw ImageError.encodingFailed }
            sized = image
        } else {
            sized = cropped
        }
        guard let destination = CGImageDestinationCreateWithURL(destination as CFURL, settings.format.contentType.identifier as CFString, 1, nil) else {
            throw ImageError.encodingFailed
        }
        var properties = metadata
        properties[kCGImageDestinationOptimizeColorForSharing] = false
        if source.isHDR {
            /// PNG stores the HDR pixels. JPEG includes an HDR gain map and an SDR image.
            properties[kCGImageDestinationEncodeRequest] = settings.format == .png
            ? kCGImageDestinationEncodeToISOHDR : kCGImageDestinationEncodeToISOGainmap
        }
        if settings.format == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = min(1, max(0, settings.quality))
            if source.hasTransparency || !bounds.contains(crop) {
                /// JPEG fills transparent pixels with the selected color.
                properties[kCGImageDestinationBackgroundColor] = settings.background.cgColor
            }
        }
        var filled = sized
        if settings.format == .png && !settings.background.transparent && (source.hasTransparency || !bounds.contains(crop)) {
            /// PNG with a fill color: the transparent areas take the color.
            let outputBounds = CGRect(x: 0, y: 0, width: sized.width, height: sized.height)
            let fill = CIImage(color: CIColor(cgColor: settings.background.cgColor)).cropped(to: outputBounds)
            guard let image = imageContext.createCGImage(
                CIImage(cgImage: sized).composited(over: fill), from: outputBounds,
                format: format, colorSpace: sized.colorSpace ?? colorSpace) else { throw ImageError.encodingFailed }
            filled = image
        }
        let output: CGImage
        if source.isHDR && settings.format == .png && filled.colorSpace.map({ CGColorSpaceUsesITUR_2100TF($0) }) != true {
            /// PNG needs a nonlinear HDR profile to store floating-point HDR pixels.
            let colorSpace = CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
            guard let rendered = imageContext.createCGImage(
                CIImage(cgImage: filled), from: CGRect(x: 0, y: 0, width: filled.width, height: filled.height),
                format: .RGBA16, colorSpace: colorSpace) else { throw ImageError.encodingFailed }
            output = rendered
        } else {
            output = filled
        }
        CGImageDestinationAddImage(destination, output, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ImageError.encodingFailed }
        try Task.checkCancellation()
    }
}

/// Choose PNG or JPEG, with JPEG quality and a background for transparent images.
struct ImageEncodingSection: View {
    @Bindable var history: EditHistory
    let hasTransparency: Bool
    let cropSize: CGSize
    let loaded: Bool
    
    var body: some View {
        CropInspectorSection("Encoding") {
            HStack {
                Text("Format")
                Spacer()
                Picker("Format", selection: $history.imageEncoding.format) {
                    Text("PNG")
                        .tag(ImageEncodingSettings.Format.png)
                    Text("JPEG")
                        .tag(ImageEncodingSettings.Format.jpeg)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            OutputSizeRow(history: history, cropSize: cropSize, loaded: loaded)
            /// Above Quality, which only JPEG has, so it stays in place
            FillColorRow(history: history, keepsTransparency: history.imageEncoding.format == .png, hasTransparency: hasTransparency)
            ImageQualityControls(history: history)
        }
    }
}

/// JPEG quality.
struct ImageQualityControls: View {
    @Bindable var history: EditHistory
    
    var body: some View {
        if history.imageEncoding.format == .jpeg {
            HStack {
                Text("Quality")
                Spacer()
                Text(history.imageEncoding.quality, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                CropResetButton("Reset Quality", applies: history.imageEncoding.quality != ImageEncodingSettings().quality) { history.imageEncoding.quality = ImageEncodingSettings().quality }
            }
            Slider(value: $history.imageEncoding.quality, in: 0...1, step: 0.01) { editing in
                if editing { history.begin() } else { history.end() }
            }
            .accessibilityLabel("JPEG quality")
            .help("Higher quality produces larger files")
        }
    }
}

/// Transparent or a color, for transparent pixels and space added around the crop. Dimmed when there is nothing to fill.
struct FillColorRow: View {
    @Bindable var history: EditHistory
    let keepsTransparency: Bool
    let hasTransparency: Bool
    private var fill: ImageBackground { history.imageEncoding.background }
    private var transparent: Bool { keepsTransparency && fill.transparent }
    
    var body: some View {
        HStack(spacing: 6) {
            Text("Fill Color")
            Spacer()
            Button {
                history.imageEncoding.background.transparent = true
            } label: {
                TransparentSwatch(selected: transparent)
            }
            .buttonStyle(.plain)
            .disabled(!keepsTransparency)
            .help(keepsTransparency ? "Keep transparent areas" : "This format can't keep transparent areas")
            ColorCircle(color: NSColor(fill.color), selected: !transparent) { history.imageEncoding.background = ImageBackground($0) }
                .frame(width: 24, height: 24)
                .help("Fill color")
            CropResetButton("Reset Fill Color", applies: fill != ImageBackground()) { history.imageEncoding.background = ImageBackground() }
        }
        .opacity(hasTransparency ? 1 : 0.4)
        .disabled(!hasTransparency)
        .help("Fills transparent areas and space added around the crop")
    }
}

/// A checkerboard circle that stands for transparency.
struct TransparentSwatch: View {
    let selected: Bool
    
    var body: some View {
        Canvas { context, size in
            let cell = size.width / 4
            for row in 0..<4 {
                for column in 0..<4 where (row + column).isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell)), with: .color(.gray.opacity(0.45)))
                }
            }
        }
        .background(.white)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(.separator, lineWidth: 1) }
        .padding(5)
        .overlay { Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2) }
        .frame(width: 24, height: 24)
        .contentShape(Circle())
    }
}

/// A color circle that opens the color panel.
struct ColorCircle: NSViewRepresentable {
    let color: NSColor
    var selected = false
    let changed: (NSColor) -> Void
    
    func makeNSView(context: Context) -> ColorCircleWell { ColorCircleWell() }
    
    func updateNSView(_ well: ColorCircleWell, context: Context) {
        well.color = color
        well.selected = selected
        well.isEnabled = context.environment.isEnabled
        well.changed = changed
    }
}

/// Show the exported image and its file information before saving.
struct ExportImageView: View {
    let image: NSImage
    let summary: ExportSummary
    
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(nsColor: .windowBackgroundColor)
            Image(nsImage: image)
                .allowedDynamicRange(.high)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ExportInformation(summary: summary)
                .padding(12)
        }
        .frame(minWidth: 300, minHeight: 200)
    }
}
