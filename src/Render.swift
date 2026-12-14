import AppKit
import CoreGraphics
import QuartzCore

/// Renders one ColorBurst frame to a CGImage at high resolution.
enum CBR {
    static let pxPerCell = 24

    static func cgImage(levels: [Int]) -> CGImage? {
        let W = CB.COLS * pxPerCell
        let H = CB.ROWS * pxPerCell
        guard let ctx = CGContext(data: nil, width: W, height: H,
                                  bitsPerComponent: 8, bytesPerRow: W * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        var li = 0
        let gap = CGFloat(pxPerCell) * 0.10
        let cornerCols: [(CGFloat, CGFloat, CGFloat)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 0)]
        for r in 0..<CB.ROWS {
            for c in 0..<CB.COLS {
                let x = CGFloat(c * pxPerCell) + gap
                let y = CGFloat((CB.ROWS - 1 - r) * pxPerCell) + gap
                let s = CGFloat(pxPerCell) - gap * 2
                let rect = CGRect(x: x, y: y, width: s, height: s)
                if CB.isFinder(col: c, row: r) {
                    let col = cornerCols[CB.finderCorner(col: c, row: r)]
                    ctx.setFillColor(CGColor(red: col.0, green: col.1, blue: col.2, alpha: 1))
                    ctx.fillEllipse(in: rect)
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    let inner = s * 0.34
                    ctx.fillEllipse(in: CGRect(x: x + (s - inner) / 2, y: y + (s - inner) / 2, width: inner, height: inner))
                } else {
                    let r12 = li < levels.count ? levels[li] : 0
                    let g12 = li + 1 < levels.count ? levels[li + 1] : 0
                    let b12 = li + 2 < levels.count ? levels[li + 2] : 0
                    li += 3
                    ctx.setFillColor(CGColor(red: CGFloat(CB.intensity(r12)) / 255.0,
                                              green: CGFloat(CB.intensity(g12)) / 255.0,
                                              blue: CGFloat(CB.intensity(b12)) / 255.0, alpha: 1))
                    ctx.fillEllipse(in: rect)
                }
            }
        }
        return ctx.makeImage()
    }

    static func image(levels: [Int]) -> NSImage? {
        guard let cg = cgImage(levels: levels) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        let im = NSImage(size: rep.size)
        im.addRepresentation(rep)
        return im
    }
}

/// Fast pattern view: swaps a CALayer image with no animation, so 20-30 fps is smooth.
final class CBPatternView: NSView {
    private let imgLayer = CALayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        imgLayer.contentsGravity = .resizeAspect
        imgLayer.isOpaque = true
        layer?.addSublayer(imgLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        imgLayer.frame = bounds
        CATransaction.commit()
    }
    func show(levels: [Int]) {
        guard let cg = CBR.cgImage(levels: levels) else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        imgLayer.contents = cg
        CATransaction.commit()
    }
    func show(image: CGImage) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        imgLayer.contents = image
        CATransaction.commit()
    }
}
