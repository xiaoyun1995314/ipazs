import Foundation
import UIKit
import ImageIO
import ZIPFoundation

enum PackageIconService {
    static func cacheURL(_ id: UUID) -> URL {
        LocalResources.support.appendingPathComponent("PackageIcons", isDirectory: true)
            .appendingPathComponent(id.uuidString + ".png")
    }

    /// `minimumPixels` rejects icons too small to look sharp (older packages
    /// often ship only a 120 px PNG) when better store artwork exists.
    static func save(from ipa: URL, id: UUID, minimumPixels: Int = 0) throws -> Bool {
        guard let data = try png(from: ipa, minimumPixels: minimumPixels) else { return false }
        let url = cacheURL(id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return true
    }

    // tvOS frequently ships its icons only inside Apple TV asset catalogs.
    // iOS cannot reliably decode those renditions, so cache the public Apple
    // Store artwork as a stable local fallback instead of showing a placeholder.
    static func pixelWidth(_ file: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return 0 }
        return props[kCGImagePropertyPixelWidth] as? Int ?? 0
    }

    static func normalizedArtwork(_ data: Data, maximumPixels: Int = 512) -> Data? {
        guard !data.isEmpty, data.count <= 6_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maximumPixels
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image).pngData()
    }

    static func saveCatalogArtwork(from url: URL, id: UUID) async throws -> Bool {
        guard url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil else { return false }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode),
              response.mimeType?.lowercased().hasPrefix("image/") == true,
              let png = normalizedArtwork(data) else { return false }
        try Task.checkCancellation()
        let destination = cacheURL(id)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: destination, options: .atomic)
        return true
    }

    /// If an IPA keeps its primary icon only in Assets.car, use Apple's public
    /// lookup artwork as a verified fallback. Match the bundle identifier exactly
    /// so a similarly named app can never supply the wrong icon.
    static func saveStoreArtwork(bundleID: String, countries: [String], id: UUID) async -> Bool {
        let expected = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !expected.isEmpty else { return false }
        var seen = Set<String>()
        for country in countries.map({ $0.uppercased() }) where seen.insert(country).inserted {
            guard var components = URLComponents(string: "https://itunes.apple.com/lookup") else { continue }
            components.queryItems = [
                URLQueryItem(name: "bundleId", value: expected),
                URLQueryItem(name: "country", value: country)
            ]
            guard let url = components.url,
                  let (data, response) = try? await HTTPClient.shared.request(url),
                  response.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = root["results"] as? [[String: Any]],
                  let match = results.first(where: {
                      (($0["bundleId"] as? String)?.lowercased()) == expected
                  }),
                  let rawArtwork = (match["artworkUrl512"] as? String) ?? (match["artworkUrl100"] as? String),
                  let artworkURL = URL(string: rawArtwork) else { continue }
            if (try? await saveCatalogArtwork(from: artworkURL, id: id)) == true {
                return true
            }
        }
        return false
    }

    static func png(from ipa: URL, minimumPixels: Int = 0) throws -> Data? {
        let archive = try Archive(url: ipa, accessMode: .read)
        guard let info = archive.first(where: {
            let parts = $0.path.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
        }), let infoData = try read(info, archive: archive, limit: 2_000_000),
              let plist = try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any] else { return nil }
        let prefix = String(info.path.dropLast("Info.plist".count))
        func iconFiles(_ value: Any?) -> [String] {
            (value as? [Any] ?? []).compactMap { $0 as? String }
        }
        func primaryIconFiles(_ value: Any?) -> [String] {
            guard let dictionary = value as? [String: Any] else { return [] }
            return iconFiles((dictionary["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconFiles"])
        }
        let declared = primaryIconFiles(plist["CFBundleIcons"]) +
            primaryIconFiles(plist["CFBundleIcons~ipad"]) +
            primaryIconFiles(plist["CFBundleIcons~iphone"]) +
            iconFiles(plist["CFBundleIconFiles"]) +
            [plistString(plist["CFBundleIconFile"])]
        let names = Set(declared.filter { !$0.isEmpty }.map {
            (($0 as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        })
        // Some vendors put declared icon PNGs in a Resources subdirectory instead
        // of beside Info.plist. Search the whole main app bundle, never extensions.
        let mainPNGs = archive.filter { entry in
            entry.type == .file && entry.path.hasPrefix(prefix) &&
                entry.path.lowercased().hasSuffix(".png")
        }
        func matchesDeclaredIcon(_ entry: Entry) -> Bool {
            let file = ((entry.path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
            return names.contains { name in
                file == name || file.hasPrefix(name + "@") || file.hasPrefix(name + "~")
            }
        }
        let primary = mainPNGs.filter(matchesDeclaredIcon)
        let conventional = mainPNGs.filter {
            let name = (($0.path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
            return name.hasPrefix("appicon") || name == "icon" ||
                name.hasPrefix("icon@") || name.hasPrefix("icon~")
        }
        // A declared primary icon wins over alternate icons, extensions and store artwork.
        var smallFallback: Data?
        for candidates in [primary, conventional] {
            var best: (pixels: Int, image: CGImage)?
            for entry in candidates {
                guard let data = try read(entry, archive: archive, limit: 8_000_000),
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = props[kCGImagePropertyPixelWidth] as? Int,
                      let height = props[kCGImagePropertyPixelHeight] as? Int,
                      width > 0, height > 0, width <= 4096, height <= 4096,
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 512
                      ] as CFDictionary) else { continue }
                if width * height > (best?.pixels ?? 0) { best = (width * height, image) }
            }
            if let best {
                let data = UIImage(cgImage: best.image).pngData()
                if best.image.width >= minimumPixels { return data }
                smallFallback = smallFallback ?? data
            }
        }
        // Some apps (especially newer asset-catalog-only packages) declare an
        // icon name that does not correspond to an extracted PNG. As a safe
        // fallback, inspect only square-ish PNGs in the main .app bundle and
        // choose the largest usable image. This avoids touching Assets.car
        // (which can trigger an Objective-C assertion when decoded incorrectly)
        // and avoids selecting ordinary wide screenshots or launch screens.
        if smallFallback == nil {
            var best: (pixels: Int, image: CGImage)?
            for entry in mainPNGs {
                guard let data = try read(entry, archive: archive, limit: 8_000_000),
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = props[kCGImagePropertyPixelWidth] as? Int,
                      let height = props[kCGImagePropertyPixelHeight] as? Int,
                      width >= 120, height >= 120, width <= 2048, height <= 2048,
                      Double(min(width, height)) / Double(max(width, height)) >= 0.88,
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 512
                      ] as CFDictionary) else { continue }
                if width * height > (best?.pixels ?? 0) { best = (width * height, image) }
            }
            if let best {
                let data = UIImage(cgImage: best.image).pngData()
                if best.image.width >= minimumPixels { return data }
                smallFallback = data
            }
        }
        // Never decode Assets.car through UIImage(named:in:): unsupported
        // catalogs can terminate the app. Store artwork remains the final
        // fallback when the IPA contains no suitable standalone PNG.
        return minimumPixels > 0 ? nil : smallFallback
    }

    private static func read(_ entry: Entry, archive: Archive, limit: Int) throws -> Data? {
        guard entry.type == .file, entry.uncompressedSize <= UInt64(limit) else { return nil }
        var data = Data()
        let checksum = try archive.extract(entry) { chunk in
            guard data.count + chunk.count <= limit else { throw ToolError.message(AppText.text("图标资源过大")) }
            data.append(chunk)
        }
        guard checksum == entry.checksum else { throw ToolError.message(AppText.text("安装包已损坏")) }
        return data
    }
}
