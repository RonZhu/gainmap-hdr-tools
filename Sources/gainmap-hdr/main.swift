import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ToolError: Error, CustomStringConvertible {
    case message(String)

    var description: String {
        switch self {
        case .message(let text): text
        }
    }
}

struct ParsedArguments {
    var positionals: [String]
    var options: [String: String]
    var flags: Set<String>
}

struct ImageSummary {
    var hasGainMap: Bool
    var width: Int
    var height: Int
    var gainMapDescription: String
}

let programName = URL(fileURLWithPath: CommandLine.arguments.first ?? "gainmap-hdr").lastPathComponent

func usage() -> String {
    """
    Gain Map HDR tools

    Usage:
      \(programName) scan <directory>
      \(programName) compress <input> <output> [--max-edge 3840] [--quality 0.82] [--clean-metadata]
      \(programName) fix-metadata <input> <output> [--quality 0.82]
      \(programName) rebuild <primary-jpeg> <gain-map-jpeg> <output> [--max-edge 3840] [--quality 0.82]

    Commands:
      scan          List JPEG/HEIC files that contain an HDR gain map.
      compress      Re-encode a JPEG while preserving and resizing its HDR gain map.
      fix-metadata  Rewrite the HDR gain map metadata namespace used by Apple gain-map JPEGs.
      rebuild       Attach a separate gain-map JPEG to a primary JPEG as ImageIO HDR auxiliary data.
    """
}

func parse(_ args: [String]) -> ParsedArguments {
    var positionals: [String] = []
    var options: [String: String] = [:]
    var flags = Set<String>()
    var index = 0

    while index < args.count {
        let value = args[index]
        if value.hasPrefix("--") {
            let key = String(value.dropFirst(2))
            if index + 1 < args.count, !args[index + 1].hasPrefix("--") {
                options[key] = args[index + 1]
                index += 2
            } else {
                flags.insert(key)
                index += 1
            }
        } else {
            positionals.append(value)
            index += 1
        }
    }

    return ParsedArguments(positionals: positionals, options: options, flags: flags)
}

func intOption(_ parsed: ParsedArguments, _ key: String, default defaultValue: Int) -> Int {
    guard let raw = parsed.options[key], let value = Int(raw) else { return defaultValue }
    return value
}

func doubleOption(_ parsed: ParsedArguments, _ key: String, default defaultValue: Double) -> Double {
    guard let raw = parsed.options[key], let value = Double(raw) else { return defaultValue }
    return value
}

func pixelSize(from properties: [String: Any]) -> (width: Int, height: Int) {
    let width = properties[kCGImagePropertyPixelWidth as String] as? Int ?? properties["PixelWidth"] as? Int ?? 0
    let height = properties[kCGImagePropertyPixelHeight as String] as? Int ?? properties["PixelHeight"] as? Int ?? 0
    return (width, height)
}

func imageSource(_ path: String) throws -> CGImageSource {
    let url = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
        throw ToolError.message("Cannot open image: \(path)")
    }
    return source
}

func imageSummary(at path: String) -> ImageSummary {
    guard let source = try? imageSource(path),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
        return ImageSummary(hasGainMap: false, width: 0, height: 0, gainMapDescription: "unreadable")
    }

    let size = pixelSize(from: properties)
    var gainMapDescription = "none"
    var hasGainMap = false

    if let auxInfo = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) as? [String: Any] {
        hasGainMap = true
        if let desc = auxInfo[kCGImageAuxiliaryDataInfoDataDescription as String] as? [String: Any],
           let gmWidth = desc["Width"] as? Int,
           let gmHeight = desc["Height"] as? Int {
            if let rawData = auxInfo[kCGImageAuxiliaryDataInfoData as String] as? Data {
                let sizeMB = Double(rawData.count) / 1_048_576.0
                gainMapDescription = "\(gmWidth)x\(gmHeight), \(String(format: "%.1f", sizeMB)) MB raw"
            } else {
                gainMapDescription = "\(gmWidth)x\(gmHeight)"
            }
        }
    }

    return ImageSummary(
        hasGainMap: hasGainMap,
        width: size.width,
        height: size.height,
        gainMapDescription: gainMapDescription
    )
}

func scanDirectory(_ directory: String) throws {
    let expanded = NSString(string: directory).expandingTildeInPath
    let rootURL = URL(fileURLWithPath: expanded)
    let extensions = Set(["jpg", "jpeg", "heic", "heif"])

    guard let enumerator = FileManager.default.enumerator(
        at: rootURL,
        includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
        options: [.skipsHiddenFiles]
    ) else {
        throw ToolError.message("Cannot read directory: \(directory)")
    }

    var hdrFiles: [(path: String, summary: ImageSummary, megabytes: Double)] = []
    var scanned = 0

    while let fileURL = enumerator.nextObject() as? URL {
        guard extensions.contains(fileURL.pathExtension.lowercased()) else { continue }
        guard let resourceValues = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              resourceValues.isRegularFile == true else { continue }

        scanned += 1
        let bytes = resourceValues.fileSize ?? 0
        let summary = imageSummary(at: fileURL.path)
        if summary.hasGainMap {
            hdrFiles.append((fileURL.path, summary, Double(bytes) / 1_048_576.0))
        }
    }

    print("Scanned \(scanned) image(s).")
    print("Found \(hdrFiles.count) HDR gain-map image(s).")

    for item in hdrFiles.sorted(by: { $0.megabytes > $1.megabytes }) {
        let relative = item.path.replacingOccurrences(of: rootURL.path + "/", with: "")
        print("- \(relative)")
        print("  \(item.summary.width)x\(item.summary.height), \(String(format: "%.1f", item.megabytes)) MB, gain map: \(item.summary.gainMapDescription)")
    }
}

func resizedPrimaryImage(from source: CGImageSource, maxEdge: Int) throws -> (image: CGImage, originalWidth: Int, originalHeight: Int) {
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
        throw ToolError.message("Cannot read image properties")
    }

    let size = pixelSize(from: properties)
    if max(size.width, size.height) > maxEdge {
        let options: [String: Any] = [
            kCGImageSourceThumbnailMaxPixelSize as String: maxEdge,
            kCGImageSourceCreateThumbnailFromImageAlways as String: true,
            kCGImageSourceCreateThumbnailWithTransform as String: true,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ToolError.message("Cannot resize primary image")
        }
        return (thumbnail, size.width, size.height)
    }

    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw ToolError.message("Cannot decode primary image")
    }
    return (image, size.width, size.height)
}

func cleanedWriteProperties(from source: CGImageSource, quality: Double, cleanMetadata: Bool) -> [String: Any] {
    var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
    properties[kCGImageDestinationLossyCompressionQuality as String] = quality
    properties.removeValue(forKey: kCGImagePropertyPixelWidth as String)
    properties.removeValue(forKey: kCGImagePropertyPixelHeight as String)
    properties.removeValue(forKey: "PixelWidth")
    properties.removeValue(forKey: "PixelHeight")

    guard cleanMetadata else { return properties }

    if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
        tiff.removeValue(forKey: kCGImagePropertyTIFFPhotometricInterpretation as String)
        properties[kCGImagePropertyTIFFDictionary as String] = tiff
    }

    if var exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
        exif[kCGImagePropertyExifColorSpace as String] = 1
        properties[kCGImagePropertyExifDictionary as String] = exif
    }

    return properties
}

func convertedToDisplayP3IfPossible(_ image: CGImage) -> CGImage {
    guard let p3ColorSpace = CGColorSpace(name: CGColorSpace.displayP3) else { return image }
    if let colorSpace = image.colorSpace, colorSpace.name == CGColorSpace.displayP3 {
        return image
    }

    let ciImage = CIImage(cgImage: image)
    let context = CIContext()
    return context.createCGImage(ciImage, from: ciImage.extent, format: .RGBA8, colorSpace: p3ColorSpace) ?? image
}

@discardableResult
func addGainMap(from source: CGImageSource, to destination: CGImageDestination, originalWidth: Int, originalHeight: Int, outputWidth: Int, outputHeight: Int, maxGainMapEdge: Int? = 960) throws -> Bool {
    guard let auxInfo = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) as? [String: Any],
          let desc = auxInfo[kCGImageAuxiliaryDataInfoDataDescription as String] as? [String: Any],
          let rawData = auxInfo[kCGImageAuxiliaryDataInfoData as String] as? Data else {
        return false
    }

    guard let gmWidth = desc["Width"] as? Int,
          let gmHeight = desc["Height"] as? Int,
          let bytesPerRow = desc["BytesPerRow"] as? Int else {
        CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, auxInfo as CFDictionary)
        return true
    }

    var scale = min(Double(outputWidth) / Double(originalWidth), Double(outputHeight) / Double(originalHeight))
    if let maxGainMapEdge, max(gmWidth, gmHeight) > 0 {
        scale = min(scale, Double(maxGainMapEdge) / Double(max(gmWidth, gmHeight)))
    }

    let targetWidth = max(Int(Double(gmWidth) * scale), 1)
    let targetHeight = max(Int(Double(gmHeight) * scale), 1)
    guard targetWidth < gmWidth || targetHeight < gmHeight else {
        CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, auxInfo as CFDictionary)
        return true
    }

    guard let colorSpace = CGColorSpace(name: CGColorSpace.linearGray),
          let provider = CGDataProvider(data: rawData as CFData),
          let gainMapImage = CGImage(
            width: gmWidth,
            height: gmHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: 0),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
          ) else {
        CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, auxInfo as CFDictionary)
        return true
    }

    let ciImage = CIImage(cgImage: gainMapImage)
    let scaled = ciImage.transformed(by: CGAffineTransform(
        scaleX: Double(targetWidth) / Double(gmWidth),
        y: Double(targetHeight) / Double(gmHeight)
    ))
    let context = CIContext()
    guard let resized = context.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)) else {
        throw ToolError.message("Cannot resize gain map")
    }

    var pixels = [UInt8](repeating: 0, count: targetWidth * targetHeight)
    guard let bitmap = CGContext(
        data: &pixels,
        width: targetWidth,
        height: targetHeight,
        bitsPerComponent: 8,
        bytesPerRow: targetWidth,
        space: colorSpace,
        bitmapInfo: 0
    ) else {
        throw ToolError.message("Cannot render resized gain map")
    }

    bitmap.interpolationQuality = .high
    bitmap.draw(resized, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

    var newInfo: [String: Any] = [:]
    newInfo[kCGImageAuxiliaryDataInfoData as String] = Data(pixels)
    var newDesc = desc
    newDesc["Width"] = targetWidth
    newDesc["Height"] = targetHeight
    newDesc["BytesPerRow"] = targetWidth
    newInfo[kCGImageAuxiliaryDataInfoDataDescription as String] = newDesc
    if let metadata = auxInfo[kCGImageAuxiliaryDataInfoMetadata as String] {
        newInfo[kCGImageAuxiliaryDataInfoMetadata as String] = metadata
    }

    CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, newInfo as CFDictionary)
    return true
}

func compress(input: String, output: String, maxEdge: Int, quality: Double, cleanMetadata: Bool) throws {
    let source = try imageSource(input)
    let resized = try resizedPrimaryImage(from: source, maxEdge: maxEdge)
    let outputURL = URL(fileURLWithPath: NSString(string: output).expandingTildeInPath)

    guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        throw ToolError.message("Cannot create output: \(output)")
    }

    let image = cleanMetadata ? convertedToDisplayP3IfPossible(resized.image) : resized.image
    let properties = cleanedWriteProperties(from: source, quality: quality, cleanMetadata: cleanMetadata)
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)

    let preserved = try addGainMap(
        from: source,
        to: destination,
        originalWidth: resized.originalWidth,
        originalHeight: resized.originalHeight,
        outputWidth: image.width,
        outputHeight: image.height
    )

    guard CGImageDestinationFinalize(destination) else {
        throw ToolError.message("ImageIO failed to write output")
    }

    let summary = imageSummary(at: output)
    print("Wrote \(output)")
    print("Primary: \(resized.originalWidth)x\(resized.originalHeight) -> \(image.width)x\(image.height)")
    print("Gain map: \(preserved ? summary.gainMapDescription : "none")")
}

func fixMetadata(input: String, output: String, quality: Double) throws {
    let source = try imageSource(input)
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw ToolError.message("Cannot decode primary image")
    }
    guard let auxInfo = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) as? [String: Any] else {
        throw ToolError.message("Input has no HDR gain map")
    }

    let metadata = CGImageMetadataCreateMutable()
    let namespace = "http://ns.apple.com/HDRGainMap/1.0/" as CFString
    let prefix = "HDRGainMap" as CFString
    CGImageMetadataRegisterNamespaceForPrefix(metadata, namespace, prefix, nil)

    guard let tag = CGImageMetadataTagCreate(namespace, prefix, "HDRGainMapVersion" as CFString, .string, "65536" as CFTypeRef) else {
        throw ToolError.message("Cannot create HDRGainMapVersion metadata tag")
    }
    CGImageMetadataSetTagWithPath(metadata, nil, "HDRGainMap:HDRGainMapVersion" as CFString, tag)

    var newAuxInfo = auxInfo
    newAuxInfo[kCGImageAuxiliaryDataInfoMetadata as String] = metadata

    let outputURL = URL(fileURLWithPath: NSString(string: output).expandingTildeInPath)
    guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        throw ToolError.message("Cannot create output: \(output)")
    }

    let properties = cleanedWriteProperties(from: source, quality: quality, cleanMetadata: false)
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, newAuxInfo as CFDictionary)

    guard CGImageDestinationFinalize(destination) else {
        throw ToolError.message("ImageIO failed to write output")
    }

    print("Wrote \(output)")
    print("Gain map metadata namespace set to HDRGainMap")
}

func grayscalePixels(from image: CGImage, width: Int, height: Int) throws -> Data {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.linearGray) else {
        throw ToolError.message("Cannot create linear gray color space")
    }

    var pixels = [UInt8](repeating: 0, count: width * height)
    guard let context = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width,
        space: colorSpace,
        bitmapInfo: 0
    ) else {
        throw ToolError.message("Cannot create grayscale context")
    }

    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return Data(pixels)
}

func rebuild(primaryPath: String, gainMapPath: String, output: String, maxEdge: Int, quality: Double) throws {
    let primarySource = try imageSource(primaryPath)
    let primary = try resizedPrimaryImage(from: primarySource, maxEdge: maxEdge)

    let gainMapSource = try imageSource(gainMapPath)
    guard let gainMapImage = CGImageSourceCreateImageAtIndex(gainMapSource, 0, nil) else {
        throw ToolError.message("Cannot decode gain-map image")
    }

    let scale = min(
        Double(primary.image.width) / Double(primary.originalWidth),
        Double(primary.image.height) / Double(primary.originalHeight)
    )
    let targetGainMapWidth = max(Int(Double(gainMapImage.width) * scale), 1)
    let targetGainMapHeight = max(Int(Double(gainMapImage.height) * scale), 1)

    guard let colorSpace = CGColorSpace(name: CGColorSpace.linearGray),
          let bitmap = CGContext(
            data: nil,
            width: targetGainMapWidth,
            height: targetGainMapHeight,
            bitsPerComponent: 8,
            bytesPerRow: targetGainMapWidth,
            space: colorSpace,
            bitmapInfo: 0
          ) else {
        throw ToolError.message("Cannot resize gain-map image")
    }

    bitmap.interpolationQuality = .high
    bitmap.draw(gainMapImage, in: CGRect(x: 0, y: 0, width: targetGainMapWidth, height: targetGainMapHeight))
    guard let resizedGainMap = bitmap.makeImage() else {
        throw ToolError.message("Cannot render gain-map image")
    }
    let gainMapData = try grayscalePixels(from: resizedGainMap, width: targetGainMapWidth, height: targetGainMapHeight)

    let outputURL = URL(fileURLWithPath: NSString(string: output).expandingTildeInPath)
    guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        throw ToolError.message("Cannot create output: \(output)")
    }

    let properties = cleanedWriteProperties(from: primarySource, quality: quality, cleanMetadata: false)
    CGImageDestinationAddImage(destination, primary.image, properties as CFDictionary)

    let auxDesc: [String: Any] = [
        "Width": targetGainMapWidth,
        "Height": targetGainMapHeight,
        "BytesPerRow": targetGainMapWidth,
        "BitsPerComponent": 8,
    ]
    let auxInfo: [String: Any] = [
        kCGImageAuxiliaryDataInfoData as String: gainMapData,
        kCGImageAuxiliaryDataInfoDataDescription as String: auxDesc,
    ]
    CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, auxInfo as CFDictionary)

    guard CGImageDestinationFinalize(destination) else {
        throw ToolError.message("ImageIO failed to write output")
    }

    print("Wrote \(output)")
    print("Primary: \(primary.image.width)x\(primary.image.height)")
    print("Gain map: \(targetGainMapWidth)x\(targetGainMapHeight)")
}

func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first, command != "-h", command != "--help" else {
        print(usage())
        return
    }

    let parsed = parse(Array(args.dropFirst()))

    switch command {
    case "scan":
        guard parsed.positionals.count == 1 else { throw ToolError.message(usage()) }
        try scanDirectory(parsed.positionals[0])

    case "compress":
        guard parsed.positionals.count == 2 else { throw ToolError.message(usage()) }
        try compress(
            input: parsed.positionals[0],
            output: parsed.positionals[1],
            maxEdge: intOption(parsed, "max-edge", default: 3840),
            quality: doubleOption(parsed, "quality", default: 0.82),
            cleanMetadata: parsed.flags.contains("clean-metadata")
        )

    case "fix-metadata":
        guard parsed.positionals.count == 2 else { throw ToolError.message(usage()) }
        try fixMetadata(
            input: parsed.positionals[0],
            output: parsed.positionals[1],
            quality: doubleOption(parsed, "quality", default: 0.82)
        )

    case "rebuild":
        guard parsed.positionals.count == 3 else { throw ToolError.message(usage()) }
        try rebuild(
            primaryPath: parsed.positionals[0],
            gainMapPath: parsed.positionals[1],
            output: parsed.positionals[2],
            maxEdge: intOption(parsed, "max-edge", default: 3840),
            quality: doubleOption(parsed, "quality", default: 0.82)
        )

    default:
        throw ToolError.message("Unknown command: \(command)\n\n\(usage())")
    }
}

do {
    try run()
} catch let error as ToolError {
    FileHandle.standardError.write(Data("\(error.description)\n".utf8))
    exit(1)
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
