import Flutter
import Foundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

/// Native iOS handler for `tech.leafyserver.yappitron/media`:
/// - `encodePhoto`: decodes HEIC/HEIF/AVIF/TIFF/JPEG/PNG/WebP via ImageIO, applies EXIF orientation,
///   strips all EXIF/GPS/XMP metadata, optionally downscales long edge, and encodes PNG (if alpha
///   pixels exist) or JPEG at the requested quality.
/// - `saveToGallery`: saves images and videos into the Photos library using `.addOnly` authorization.
/// - `openAppSettings`: opens iOS Settings for Yappitron.
final class YapPhotoEncoder {

  private static let workQueue = DispatchQueue(
    label: "tech.leafyserver.yappitron.media",
    qos: .userInitiated
  )

  static func register(channel: FlutterMethodChannel) {
    channel.setMethodCallHandler { call, result in
      handle(call, result: result)
    }
  }

  private static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "encodePhoto":
      guard let typedBytes = args["bytes"] as? FlutterStandardTypedData, !typedBytes.data.isEmpty else {
        result(FlutterError(code: "INVALID_ARGS", message: "encodePhoto requires non-empty bytes", details: nil))
        return
      }
      let maxEdge = (args["maxEdge"] as? NSNumber)?.intValue
      let rawQuality = (args["quality"] as? NSNumber)?.intValue ?? 85
      let quality = max(1, min(100, rawQuality))
      let stripMetadata = (args["stripMetadata"] as? Bool) ?? true
      let squareCrop = (args["squareCrop"] as? Bool) ?? false
      let forceJpeg = (args["forceJpeg"] as? Bool) ?? false

      workQueue.async {
        do {
          let encoded = try encodePhoto(
            data: typedBytes.data,
            maxEdge: maxEdge,
            quality: quality,
            stripMetadata: stripMetadata,
            squareCrop: squareCrop,
            forceJpeg: forceJpeg
          )
          DispatchQueue.main.async {
            result(encoded)
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "ENCODE_FAILED", message: error.localizedDescription, details: nil))
          }
        }
      }

    case "saveToGallery":
      guard let typedBytes = args["bytes"] as? FlutterStandardTypedData, !typedBytes.data.isEmpty else {
        result(false)
        return
      }
      let name = args["name"] as? String ?? ""
      let mime = args["mime"] as? String ?? "application/octet-stream"
      saveToGallery(data: typedBytes.data, name: name, mime: mime, result: result)

    case "openAppSettings":
      DispatchQueue.main.async {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
          result(false)
          return
        }
        UIApplication.shared.open(url, options: [:]) { success in
          result(success)
        }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Native ImageIO Photo Encoding

  private enum EncodeError: LocalizedError {
    case invalidSource
    case decodeFailed
    case destinationFailed
    case finalizeFailed

    var errorDescription: String? {
      switch self {
      case .invalidSource: return "Unable to create CGImageSource from input bytes"
      case .decodeFailed: return "Unable to decode input image"
      case .destinationFailed: return "Unable to create CGImageDestination"
      case .finalizeFailed: return "Unable to finalize encoded image"
      }
    }
  }

  private static func encodePhoto(
    data: Data,
    maxEdge: Int?,
    quality: Int,
    stripMetadata: Bool,
    squareCrop: Bool,
    forceJpeg: Bool
  ) throws -> [String: Any] {
    return try autoreleasepool {
      let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
      guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
        throw EncodeError.invalidSource
      }

      var cgImage = try decodeOrientedImage(source: source, maxEdge: maxEdge, squareCrop: squareCrop)

      if squareCrop {
        let side = min(cgImage.width, cgImage.height)
        let cropRect = CGRect(
          x: (cgImage.width - side) / 2,
          y: (cgImage.height - side) / 2,
          width: side,
          height: side
        )
        let cropped = cgImage.cropping(to: cropRect) ?? cgImage
        let dstEdge = (maxEdge != nil && maxEdge! > 0) ? min(maxEdge!, side) : side
        cgImage = renderImage(cropped, size: CGSize(width: dstEdge, height: dstEdge), opaqueWhite: forceJpeg)
      } else if forceJpeg {
        cgImage = renderImage(
          cgImage,
          size: CGSize(width: cgImage.width, height: cgImage.height),
          opaqueWhite: true
        )
      }

      if forceJpeg {
        let maxAvatarBytes = 200 * 1024
        let startQ = Double(quality) / 100.0
        var qualities: [Double] = [startQ]
        for q in [0.85, 0.72, 0.55] where q < startQ - 0.005 {
          qualities.append(q)
        }
        var bestData = Data()
        for q in qualities {
          let encoded = try encodeDestination(
            cgImage: cgImage,
            usePng: false,
            quality: q,
            stripMetadata: stripMetadata
          )
          bestData = encoded
          if encoded.count <= maxAvatarBytes {
            break
          }
        }
        return [
          "bytes": FlutterStandardTypedData(bytes: bestData),
          "mime": "image/jpeg",
          "width": cgImage.width,
          "height": cgImage.height,
        ]
      }

      let usePng = hasRealTransparency(cgImage)
      let mime = usePng ? "image/png" : "image/jpeg"
      let outputData = try encodeDestination(
        cgImage: cgImage,
        usePng: usePng,
        quality: Double(quality) / 100.0,
        stripMetadata: stripMetadata
      )

      return [
        "bytes": FlutterStandardTypedData(bytes: outputData),
        "mime": mime,
        "width": cgImage.width,
        "height": cgImage.height,
      ]
    }
  }

  private static func renderImage(_ image: CGImage, size: CGSize, opaqueWhite: Bool) -> CGImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    format.opaque = opaqueWhite
    let renderer = UIGraphicsImageRenderer(size: size, format: format)
    let rendered = renderer.image { ctx in
      if opaqueWhite {
        UIColor.white.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
      }
      UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
    }
    return rendered.cgImage ?? image
  }

  private static func encodeDestination(
    cgImage: CGImage,
    usePng: Bool,
    quality: Double,
    stripMetadata: Bool
  ) throws -> Data {
    let targetType: CFString = (usePng ? UTType.png.identifier : UTType.jpeg.identifier) as CFString
    let outputData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(outputData, targetType, 1, nil) else {
      throw EncodeError.destinationFailed
    }

    // Intentionally pass no source EXIF/GPS/TIFF/XMP dictionaries so all metadata is stripped.
    var destProps: [CFString: Any] = [:]
    if !usePng {
      destProps[kCGImageDestinationLossyCompressionQuality] = quality
    }
    if stripMetadata {
      destProps[kCGImagePropertyExifDictionary] = kCFNull
      destProps[kCGImagePropertyGPSDictionary] = kCFNull
      destProps[kCGImagePropertyIPTCDictionary] = kCFNull
      destProps[kCGImagePropertyTIFFDictionary] = kCFNull
    }

    CGImageDestinationAddImage(destination, cgImage, destProps as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      throw EncodeError.finalizeFailed
    }
    return outputData as Data
  }

  private static func decodeOrientedImage(source: CGImageSource, maxEdge: Int?, squareCrop: Bool) throws -> CGImage {
    let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let rawWidth = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
    let rawHeight = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
    let origLongEdge = max(rawWidth, rawHeight)
    let origShortEdge = min(rawWidth, rawHeight)

    let targetMaxPixelSize: Int
    if let requested = maxEdge, requested > 0 {
      if squareCrop && origShortEdge > 0 && origLongEdge > 0 {
        if origShortEdge > requested {
          let desiredLong = Int(ceil(Double(origLongEdge) * Double(requested) / Double(origShortEdge)))
          targetMaxPixelSize = min(origLongEdge, min(8192, max(requested, desiredLong)))
        } else {
          targetMaxPixelSize = origLongEdge
        }
      } else if origLongEdge > 0 {
        targetMaxPixelSize = min(origLongEdge, requested)
      } else {
        targetMaxPixelSize = requested
      }
    } else if origLongEdge > 0 {
      targetMaxPixelSize = origLongEdge
    } else {
      targetMaxPixelSize = 0
    }

    if targetMaxPixelSize > 0 {
      let thumbOptions: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: targetMaxPixelSize,
      ]
      if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
        return thumb
      }
    }

    guard let fallback = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      throw EncodeError.decodeFailed
    }
    let rawOrientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
    return orientAndScale(fallback, exifOrientation: rawOrientation, maxEdge: squareCrop ? nil : maxEdge)
  }

  private static func orientAndScale(
    _ image: CGImage,
    exifOrientation: UInt32,
    maxEdge: Int?
  ) -> CGImage {
    let uiOrientation = uiImageOrientation(fromExif: exifOrientation)
    let uiImage = UIImage(cgImage: image, scale: 1.0, orientation: uiOrientation)
    let orientedSize = uiImage.size
    let longEdge = max(orientedSize.width, orientedSize.height)

    var targetSize = orientedSize
    var needsScale = false
    if let requested = maxEdge, requested > 0, longEdge > CGFloat(requested) {
      let scale = CGFloat(requested) / longEdge
      targetSize = CGSize(
        width: max(1, (orientedSize.width * scale).rounded()),
        height: max(1, (orientedSize.height * scale).rounded())
      )
      needsScale = true
    }

    if uiOrientation == .up && !needsScale {
      return image
    }

    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    format.opaque = false
    let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
    let rendered = renderer.image { _ in
      uiImage.draw(in: CGRect(origin: .zero, size: targetSize))
    }
    return rendered.cgImage ?? image
  }

  private static func uiImageOrientation(fromExif orientation: UInt32) -> UIImage.Orientation {
    switch orientation {
    case 2: return .upMirrored
    case 3: return .down
    case 4: return .downMirrored
    case 5: return .leftMirrored
    case 6: return .right
    case 7: return .rightMirrored
    case 8: return .left
    default: return .up
    }
  }

  private static func hasRealTransparency(_ image: CGImage) -> Bool {
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast:
      return false
    default:
      break
    }

    let width = image.width
    let height = image.height
    guard width > 0, height > 0 else { return false }

    // Fast path: inspect raw 8-bit 32-bpp pixel alpha bytes directly with zero extra allocation.
    let byteOrder = image.bitmapInfo.intersection(.byteOrderMask)
    let is32Little = byteOrder == .byteOrder32Little
    let is32BigOrDefault = byteOrder == .byteOrder32Big || byteOrder == .byteOrderDefault
    if image.bitsPerComponent == 8,
       image.bitsPerPixel == 32,
       (is32Little || is32BigOrDefault),
       let cfData = image.dataProvider?.data,
       let basePtr = CFDataGetBytePtr(cfData) {
      let alphaOffset: Int?
      switch image.alphaInfo {
      case .premultipliedLast, .last:
        alphaOffset = is32Little ? 0 : 3
      case .premultipliedFirst, .first:
        alphaOffset = is32Little ? 3 : 0
      default:
        alphaOffset = nil
      }

      let srcBytesPerRow = image.bytesPerRow
      if let alphaOffset = alphaOffset,
         srcBytesPerRow >= width * 4,
         CFDataGetLength(cfData) >= srcBytesPerRow * height {
        for y in 0..<height {
          let rowBase = y * srcBytesPerRow + alphaOffset
          var x = 0
          while x < width {
            if basePtr[rowBase + x * 4] < 255 {
              return true
            }
            x += 1
          }
        }
        return false
      }
    }

    // Fallback: scan in small strips (capped at <= 1 MB) into a reusable RGBA buffer.
    let stripBytesPerRow = width * 4
    let maxStripRows = max(1, min(64, (1024 * 1024) / max(1, stripBytesPerRow)))
    let stripHeight = min(height, maxStripRows)
    var pixels = [UInt8](repeating: 255, count: stripBytesPerRow * stripHeight)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

    var y = 0
    while y < height {
      let rows = min(stripHeight, height - y)
      let foundTransparent = autoreleasepool { () -> Bool in
        guard let stripImage = image.cropping(to: CGRect(x: 0, y: y, width: width, height: rows)) else {
          return false
        }
        let drew: Bool = pixels.withUnsafeMutableBytes { rawBuf in
          guard let baseAddress = rawBuf.baseAddress,
                let context = CGContext(
                  data: baseAddress,
                  width: width,
                  height: rows,
                  bitsPerComponent: 8,
                  bytesPerRow: stripBytesPerRow,
                  space: colorSpace,
                  bitmapInfo: bitmapInfo
                ) else {
            return false
          }
          context.setBlendMode(.copy)
          context.draw(stripImage, in: CGRect(x: 0, y: 0, width: width, height: rows))
          return true
        }
        guard drew else { return false }

        var idx = 3
        let total = rows * stripBytesPerRow
        while idx < total {
          if pixels[idx] < 255 {
            return true
          }
          idx += 4
        }
        return false
      }
      if foundTransparent {
        return true
      }
      y += rows
    }
    return false
  }

  // MARK: - Save to Photos Library

  private static func saveToGallery(
    data: Data,
    name: String,
    mime: String,
    result: @escaping FlutterResult
  ) {
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async { result(false) }
        return
      }

      let isVideo = mime.lowercased().hasPrefix("video/")
      if isVideo {
        saveVideoToPhotos(data: data, name: name, mime: mime, result: result)
      } else {
        saveImageToPhotos(data: data, name: name, result: result)
      }
    }
  }

  private static func saveImageToPhotos(
    data: Data,
    name: String,
    result: @escaping FlutterResult
  ) {
    PHPhotoLibrary.shared().performChanges({
      let request = PHAssetCreationRequest.forAsset()
      let options = PHAssetResourceCreationOptions()
      let cleaned = sanitizeFilename(name)
      if !cleaned.isEmpty {
        options.originalFilename = cleaned
      }
      request.addResource(with: .photo, data: data, options: options)
    }) { success, _ in
      DispatchQueue.main.async { result(success) }
    }
  }

  private static func saveVideoToPhotos(
    data: Data,
    name: String,
    mime: String,
    result: @escaping FlutterResult
  ) {
    workQueue.async {
      let ext = videoExtension(name: name, mime: mime)
      let tempURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("yap_save_\(UUID().uuidString).\(ext)")

      do {
        try data.write(to: tempURL, options: .atomic)
      } catch {
        DispatchQueue.main.async { result(false) }
        return
      }

      PHPhotoLibrary.shared().performChanges({
        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: tempURL)
      }) { success, _ in
        try? FileManager.default.removeItem(at: tempURL)
        DispatchQueue.main.async { result(success) }
      }
    }
  }

  private static func sanitizeFilename(_ raw: String) -> String {
    let base = (raw as NSString).lastPathComponent
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
    let filtered = base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
    return String(filtered).trimmingCharacters(in: CharacterSet(charactersIn: "."))
  }

  private static func videoExtension(name: String, mime: String) -> String {
    let fromName = (name as NSString).pathExtension.lowercased()
    if ["mp4", "mov", "m4v"].contains(fromName) {
      return fromName
    }
    switch mime.lowercased() {
    case "video/quicktime": return "mov"
    default: return "mp4"
    }
  }
}
