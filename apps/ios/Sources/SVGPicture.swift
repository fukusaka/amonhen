import UIKit

/// SVG の絵（macOS の NSImage(data:) が SVG を読むのと同じ）。UIKit は SVG を読めないので、システムの CoreSVG を
/// 名前で引いて描く（WebKit は使わない）。読めなければ nil。
enum SVGPicture {
    /// ファイルの拡張子が SVG か。
    static func isSVG(_ path: String) -> Bool { (path as NSString).pathExtension.lowercased() == "svg" }

    private typealias Create = @convention(c) (CFData, CFDictionary?) -> OpaquePointer?
    private typealias CanvasSize = @convention(c) (OpaquePointer) -> CGSize
    private typealias Draw = @convention(c) (CGContext, OpaquePointer) -> Void
    private typealias Release = @convention(c) (OpaquePointer) -> Void

    private struct Functions {
        let create: Create
        let size: CanvasSize
        let draw: Draw
        let release: Release
    }

    nonisolated(unsafe) private static let functions: Functions? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/CoreSVG.framework/CoreSVG", RTLD_NOW),
              let create = dlsym(handle, "CGSVGDocumentCreateFromData"),
              let size = dlsym(handle, "CGSVGDocumentGetCanvasSize"),
              let draw = dlsym(handle, "CGContextDrawSVGDocument"),
              let release = dlsym(handle, "CGSVGDocumentRelease") else { return nil }
        return Functions(
            create: unsafeBitCast(create, to: Create.self), size: unsafeBitCast(size, to: CanvasSize.self),
            draw: unsafeBitCast(draw, to: Draw.self), release: unsafeBitCast(release, to: Release.self))
    }()

    /// `data` の SVG を、絵の大きさ（pt）の `scale` 倍のピクセルで描いた画像（画素を比べられるようにビットマップに
    /// する）。大きさのない絵は 300 × 150（ブラウザの既定）。
    static func image(_ data: Data, scale: CGFloat = 2) -> UIImage? {
        guard let functions, let document = functions.create(data as CFData, nil) else { return nil }
        defer { functions.release(document) }
        var size = functions.size(document)
        if !(size.width > 0 && size.height > 0) || !size.width.isFinite || !size.height.isFinite {
            size = CGSize(width: 300, height: 150)
        }
        // 大きすぎる絵はピクセルを抑える（1 辺 4096 px まで）。
        let pixels = max(size.width, size.height) * scale
        let format = UIGraphicsImageRendererFormat()
        format.scale = pixels > 4096 ? scale * 4096 / pixels : scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            // CoreSVG は CG の向き（下が原点）で描くので、上下を返す。
            let cg = context.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            functions.draw(cg, document)
        }
    }
}
