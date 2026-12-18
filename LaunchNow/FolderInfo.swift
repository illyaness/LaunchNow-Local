import Foundation
import AppKit
import UniformTypeIdentifiers

/// The cached bitmap and the incoming app must end at the same pixel, including at odd sizes.
/// Coordinates are in points from the top left of the icon (SwiftUI convention).
struct FolderIconLayout {
    let side: CGFloat

    func frame(for index: Int) -> CGRect? {
        guard (0..<4).contains(index), side > 0 else { return nil }
        let outer = round(side * 0.12)
        let inner = round((side - 2 * outer) * 0.08 * 2) / 2
        let width = side - 2 * (outer + inner)
        let spacing = max(1, round(width * 0.04 * 2) / 2)
        let tile = max(0.5, floor(width - spacing) / 2)
        let x = outer + inner + CGFloat(index % 2) * (tile + spacing)
        let y = outer + inner + CGFloat(index / 2) * (tile + spacing)
        return CGRect(x: x, y: y, width: tile, height: tile)
    }
}

struct FolderInfo: Identifiable, Equatable {
    // Cache for rendered folder icons to avoid re-drawing on every access
    private static let iconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256 // reasonable upper bound
        return cache
    }()

    // Notification when a folder icon finishes rendering and updates the cache
    static let folderIconDidUpdate = Notification.Name("FolderIconDidUpdate")

    static func clearIconCache() {
        iconCache.removeAllObjects()
    }

    // Fast placeholder to avoid blocking UI while real icon is rendered
    private static func placeholderFolderIcon(of side: CGFloat) -> NSImage {
        let normalizedSide = max(16, side)
        let base = NSImage(named: NSImage.folderName) ?? NSWorkspace.shared.icon(for: .folder)
        // Resize to exact requested side
        let size = NSSize(width: normalizedSide, height: normalizedSide)
        let img = NSImage(size: size)
        img.lockFocus()
        defer { img.unlockFocus() }
        NSGraphicsContext.current?.imageInterpolation = .high
        base.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 0.8)
        return img
    }

    // Build a cache key that reflects folder id, requested side, and the first 4 app ids
    private func folderIconCacheKey(side: CGFloat) -> String {
        let normalizedSide = max(16, side)
        let appIds = apps.prefix(4).map { $0.id }.joined(separator: ",")
        return "folderIcon:\(id):\(Int(normalizedSide)):[\(appIds)]"
    }

    let id: String
    var name: String
    var apps: [AppInfo]
    let createdAt: Date
    
    init(id: String = UUID().uuidString, name: String = NSLocalizedString("Untitled", comment: "Untitled"), apps: [AppInfo] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.apps = apps
        self.createdAt = createdAt
    }
    
    var folderIcon: NSImage { 
        // 每次访问都重新生成图标，确保反映最新的应用状态
        let icon = icon(of: 72)
        return icon
    }

    func icon(of side: CGFloat) -> NSImage {
        let normalizedSide = max(16, side)
        let key = folderIconCacheKey(side: normalizedSide) as NSString
        // Fast path: cached image exists
        if let cached = Self.iconCache.object(forKey: key) {
            return cached
        }
        // Return placeholder immediately to keep UI responsive
        let placeholder = Self.placeholderFolderIcon(of: normalizedSide)
        Self.iconCache.setObject(placeholder, forKey: key)
        // Render real icon off the main thread using Core Graphics
        DispatchQueue.global(qos: .userInitiated).async { [apps, id, normalizedSide] in
            let rendered = Self.renderFolderIcon(apps: apps, side: normalizedSide)
            DispatchQueue.main.async {
                Self.iconCache.setObject(rendered, forKey: key)
                NotificationCenter.default.post(name: FolderInfo.folderIconDidUpdate, object: id)
            }
        }
        return placeholder
    }

    private static func renderFolderIcon(apps: [AppInfo], side: CGFloat) -> NSImage {
        return autoreleasepool { () -> NSImage in
            let scale: CGFloat = 2.0
            let pixelSize = NSSize(width: side * scale, height: side * scale)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let context = CGContext(
                data: nil,
                width: Int(pixelSize.width),
                height: Int(pixelSize.height),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return NSImage(size: NSSize(width: side, height: side))
            }
            context.interpolationQuality = .high
            context.setShouldAntialias(true)

            let layout = FolderIconLayout(side: side)
            for (index, app) in apps.prefix(4).enumerated() {
                guard let frame = layout.frame(for: index) else { continue }
                let iconRect = CGRect(x: frame.minX * scale, y: (side - frame.maxY) * scale,
                                      width: frame.width * scale, height: frame.height * scale)

                let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsContext

                let iconToDraw: NSImage = {
                    if app.icon.size.width > 0 && app.icon.size.height > 0 {
                        return app.icon
                    } else {
                        return NSWorkspace.shared.icon(forFile: app.url.path)
                    }
                }()
                iconToDraw.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)

                NSGraphicsContext.restoreGraphicsState()
            }

            guard let cgImage = context.makeImage() else {
                return NSImage(size: NSSize(width: side, height: side))
            }
            let result = NSImage(cgImage: cgImage, size: NSSize(width: side, height: side))
            return result
        }
    }
    
    static func == (lhs: FolderInfo, rhs: FolderInfo) -> Bool {
        lhs.id == rhs.id
    }
}

enum LaunchpadItem: Identifiable, Equatable {
    // Shared transparent image to reduce allocations for empty placeholders
    private static let transparentImage: NSImage = {
        let size = NSSize(width: 1, height: 1)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.clear.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        img.unlockFocus()
        return img
    }()

    case app(AppInfo)
    case folder(FolderInfo)
    case empty(String)
    
    var id: String {
        switch self {
        case .app(let app):
            return "app_\(app.id)"
        case .folder(let folder):
            return "folder_\(folder.id)"
        case .empty(let token):
            return "empty_\(token)"
        }
    }
    
    var name: String {
        switch self {
        case .app(let app):
            return app.name
        case .folder(let folder):
            return folder.name
        case .empty:
            return ""
        }
    }
    
    var icon: NSImage {
        switch self {
        case .app(let app):
            return app.icon
        case .folder(let folder):
            let icon = folder.folderIcon
            return icon
        case .empty:
            // Use shared transparent placeholder to minimize allocations
            return LaunchpadItem.transparentImage
        }
    }

    // 方便判断：若为 .app 返回 AppInfo，否则为 nil
    var appInfoIfApp: AppInfo? {
        if case let .app(app) = self { return app }
        return nil
    }
    
    static func == (lhs: LaunchpadItem, rhs: LaunchpadItem) -> Bool {
        lhs.id == rhs.id
    }
}
