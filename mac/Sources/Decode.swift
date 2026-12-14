import Foundation
import CoreGraphics

/// Decode a ColorBurst frame from a BGRA camera frame.
/// Finds the four coloured corner blocks, samples the grid, quantises to 12 levels.
struct CBDecoder {
    static func decodeBGRA(data: UnsafeRawBufferPointer, w: Int, h: Int, stride: Int) -> (seq: Int, total: Int, chunk: Data)? {
        let px = data.bindMemory(to: UInt8.self)
        // Sample a coarse grid to find the strongest corner colour in each corner area.
        let cols = 96, rows = 96
        var rSum: [Int] = []
        func coarse(x: Int, y: Int) -> (Int, Int, Int) {
            let cx = min(max(x, 0), w - 1); let cy = min(max(y, 0), h - 1)
            let o = cy * stride + cx * 4
            return (Int(px[o + 2]), Int(px[o + 1]), Int(px[o]))
        }
        var bestR = -100000, bestG = -100000, bestB = -100000, bestY = -100000
        var rX = 0, rY = 0, gX = 0, gY = 0, bX = 0, bY = 0, yX = 0, yY = 0
        for yi in 0..<rows {
            let y = yi * h / rows
            for xi in 0..<cols {
                let x = xi * w / cols
                let (r, g, b) = coarse(x: x, y: y)
                let sR = r - g - b; if sR > bestR { bestR = sR; rX = x; rY = y }
                let sG = g - r - b; if sG > bestG { bestG = sG; gX = x; gY = y }
                let sB = b - r - g; if sB > bestB { bestB = sB; bX = x; bY = y }
                let sY = r + g - 2 * b; if sY > bestY { bestY = sY; yX = x; yY = y }
            }
        }
        guard bestR > 30, bestG > 30, bestB > 30, bestY > 30 else { return nil }
        // Centre of each 3x3 finder block: weighted centroid of strong pixels,
        // run twice so the window recentres on the block, not on one edge pixel.
        func refine(cx: Int, cy: Int, score: (Int, Int, Int) -> Int) -> CGPoint {
            var centre = CGPoint(x: CGFloat(cx), y: CGFloat(cy))
            for _ in 0..<3 {
                var sx = 0, sy = 0, sw = 0
                let rad = max(w, h) / 14
                let ccx = Int(centre.x), ccy = Int(centre.y)
                var y = max(0, ccy - rad)
                while y <= min(h - 1, ccy + rad) {
                    var x = max(0, ccx - rad)
                    while x <= min(w - 1, ccx + rad) {
                        let (r, g, b) = coarse(x: x, y: y)
                        let s = score(r, g, b)
                        if s > 50 { sx += x * s; sy += y * s; sw += s }
                        x += 2
                    }
                    y += 2
                }
                if sw == 0 { break }
                centre = CGPoint(x: CGFloat(sx) / CGFloat(sw), y: CGFloat(sy) / CGFloat(sw))
            }
            return centre
        }
        // Logical row 0 is shown at the bottom of the screen.
        // tl/tr/bl/br here mean logical corners: row 0 left/right, then last row left/right.
        // red = bottom-left, green = bottom-right, blue = top-left, yellow = top-right.
        let tl = refine(cx: rX, cy: rY) { r, g, b in r - g - b }
        let tr = refine(cx: gX, cy: gY) { r, g, b in g - r - b }
        let bl = refine(cx: bX, cy: bY) { r, g, b in b - r - g }
        let br = refine(cx: yX, cy: yY) { r, g, b in r + g - 2 * b }
        func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        var minD = dist(tl, tr)
        minD = min(minD, dist(tl, bl)); minD = min(minD, dist(tr, br)); minD = min(minD, dist(bl, br))
        guard minD > 60 else { return nil }
        let cellEst = minD / CGFloat(CB.COLS - 1)
        // Finder block centre = centre of its 3x3 cells. Map cell centres by bilinear
        // between the four block centres: TL(1,1) TR(COLS-2,1) BL(1,ROWS-2) BR(COLS-2,ROWS-2).
        // Second pass moves each corner outward by one cell, which fixes the
        // case where the strongest pixel sits at the outer edge of a block.
        let levels = sampleGrid(px: px.baseAddress!, w: w, h: h, stride: stride,
                                tl: tl, tr: tr, bl: bl, br: br, cellEst: cellEst)
        if let p = CB.parseFrameLevels(levels) { return p }
        // Retry once with a wider outward shift from the outermost finder pixel.
        let levels2 = sampleGrid(px: px.baseAddress!, w: w, h: h, stride: stride,
                                 tl: CGPoint(x: tl.x - cellEst, y: tl.y + cellEst),
                                 tr: CGPoint(x: tr.x + cellEst, y: tr.y + cellEst),
                                 bl: CGPoint(x: bl.x - cellEst, y: bl.y - cellEst),
                                 br: CGPoint(x: br.x + cellEst, y: br.y - cellEst),
                                 cellEst: cellEst)
        return CB.parseFrameLevels(levels2)
    }

    private static func sampleGrid(px: UnsafePointer<UInt8>, w: Int, h: Int, stride: Int,
                                   tl: CGPoint, tr: CGPoint, bl: CGPoint, br: CGPoint, cellEst: CGFloat) -> [Int] {
        // Map cell (col,row) centre using bilinear between finder-block centres.
        // Block centres correspond to grid coords: TL(1,1) TR(COLS-2,1) BL(1,ROWS-2) BR(COLS-2,ROWS-2).
        var levels: [Int] = []
        levels.reserveCapacity(CB.dataCells * 3)
        let span = CGFloat(CB.COLS - 3) // distance in cells between block centres horizontally
        for row in 0..<CB.ROWS {
            for col in 0..<CB.COLS {
                if CB.isFinder(col: col, row: row) { continue }
                let u: Float = Float(col - 1) / Float(CB.COLS - 3)
                let v: Float = Float(row - 1) / Float(CB.ROWS - 3)
                let a1: Float = (1.0 - u) * (1.0 - v)
                let a2: Float = u * (1.0 - v)
                let a3: Float = (1.0 - u) * v
                let a4: Float = u * v
                let pxF: Float = a1 * Float(tl.x) + a2 * Float(tr.x) + a3 * Float(bl.x) + a4 * Float(br.x)
                let pyF: Float = a1 * Float(tl.y) + a2 * Float(tr.y) + a3 * Float(bl.y) + a4 * Float(br.y)
                _ = span; _ = cellEst
                let cx = Int(pxF.rounded()); let cy = Int(pyF.rounded())
                guard cx >= 0, cx < w, cy >= 0, cy < h else { levels.append(contentsOf: [0, 0, 0]); continue }
                // average a 3x3 patch around the sample point: calms camera noise
                var sr = 0, sg = 0, sb = 0
                for dy in -2...2 {
                    for dx in -2...2 {
                        let ax = cx + dx, ay = cy + dy
                        if ax < 0 || ay < 0 || ax >= w || ay >= h { continue }
                        let oo = ay * stride + ax * 4
                        sb += Int(px[oo]); sg += Int(px[oo + 1]); sr += Int(px[oo + 2])
                    }
                }
                let n = 25
                levels.append(quant(sr / n)); levels.append(quant(sg / n)); levels.append(quant(sb / n))
            }
        }
        return levels
    }

    static func quant(_ v: Int) -> Int {
        // nearest of 12 levels spaced 23 apart (0,23,...,253)
        let q = (v + 11) / 23
        return min(11, max(0, q))
    }
}
