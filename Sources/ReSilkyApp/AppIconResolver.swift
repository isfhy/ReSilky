// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class AppIconResolver {
    static let shared = AppIconResolver()

    private struct CachedEntry {
        let path: String
        let mtime: TimeInterval?
        let iconDataURI: String?
        let appCategoryType: String?
        let attemptedNativeIcon: Bool
    }

    private let maxEntries = 48
    private var entries: [CachedEntry] = []
    private lazy var genericPlaceholderFingerprints: [Data] = buildGenericFingerprints()

    private init() {}

    func clearCache() {
        entries.removeAll()
    }

    func resolve(
        bundleURL: URL?,
        allowNativeIcon: Bool
    ) -> (iconDataURI: String?, appCategoryType: String?) {
        guard let rawURL = bundleURL?.standardizedFileURL else {
            return (nil, nil)
        }
        let path = rawURL.path
        guard path.hasSuffix(".app") else {
            return (nil, nil)
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            return (nil, nil)
        }

        let mtime = (try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate
        if let idx = entries.firstIndex(where: { $0.path == path }) {
            let cached = entries[idx]
            if cached.mtime == mtime && (!allowNativeIcon || cached.attemptedNativeIcon) {
                return (allowNativeIcon ? cached.iconDataURI : nil, cached.appCategoryType)
            }
            entries.remove(at: idx)
        }

        let categoryType = readApplicationCategory(at: rawURL)
        let dataURI = allowNativeIcon ? extractNativeAppIconDataURI(at: path) : nil

        entries.append(CachedEntry(
            path: path,
            mtime: mtime,
            iconDataURI: dataURI,
            appCategoryType: categoryType,
            attemptedNativeIcon: allowNativeIcon
        ))
        while entries.count > maxEntries {
            entries.removeFirst()
        }
        return (dataURI, categoryType)
    }

    private func readApplicationCategory(at bundleURL: URL) -> String? {
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let raw = dict["LSApplicationCategoryType"] as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func extractNativeAppIconDataURI(at appPath: String) -> String? {
        autoreleasepool {
            let icon = NSWorkspace.shared.icon(forFile: appPath)
            guard let pngData = renderPNG64(icon) else {
                return nil
            }
            if pngData.count < 100 || pngData.count > 64_000 {
                return nil
            }
            if genericPlaceholderFingerprints.contains(pngData) {
                return nil
            }
            return "data:image/png;base64," + pngData.base64EncodedString()
        }
    }

    private func buildGenericFingerprints() -> [Data] {
        autoreleasepool {
            var list: [Data] = []
            for ut in [UTType.applicationBundle, .unixExecutable, .bundle] {
                if let png = renderPNG64(NSWorkspace.shared.icon(for: ut)) {
                    list.append(png)
                }
            }
            return list
        }
    }

    private func renderPNG64(_ image: NSImage) -> Data? {
        let px = 64
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = NSSize(width: px, height: px)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        image.draw(
            in: NSRect(x: 0, y: 0, width: px, height: px),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        return rep.representation(using: .png, properties: [:])
    }
}
