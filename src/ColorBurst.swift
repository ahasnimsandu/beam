import Foundation
import CoreGraphics

/// ColorBurst v2 (turbo): 36x36 colour-dot grid.
/// Each dot carries one of 1728 colours (12 levels R x 12 G x 12 B).
/// We use 1024 of those colours, so each dot carries 10 bits:
/// value v (0...1023) -> digits (v/144, (v/12)%12, v%12).
/// Finder blocks: 3x3 at each corner, coloured red/green/blue/yellow.
/// Frame bytes: [magic 'C','B'][seq u16][total u16][len u16][payload][crc32 u32], zero padded.
enum CB {
    static let COLS = 36
    static let ROWS = 36
    static let finderSize = 3
    static let finderCells = 4 * finderSize * finderSize       // 36
    static let dataCells = COLS * ROWS - finderCells           // 1260
    static let bitsPerFrame = dataCells * 10                   // 12600 bits
    static let bytesPerFrame = bitsPerFrame / 8                // 1575
    static let payloadMax = bytesPerFrame - 12                 // header 8 + crc 4
    static let levelsPerChannel = 12
    static let magic: [UInt8] = [0x43, 0x42]

    static func isFinder(col: Int, row: Int) -> Bool {
        (col < finderSize && row < finderSize) ||
        (col >= COLS - finderSize && row < finderSize) ||
        (col < finderSize && row >= ROWS - finderSize) ||
        (col >= COLS - finderSize && row >= ROWS - finderSize)
    }
    static func finderCorner(col: Int, row: Int) -> Int {
        if col < finderSize && row < finderSize { return 0 }
        if col >= COLS - finderSize && row < finderSize { return 1 }
        if col < finderSize && row >= ROWS - finderSize { return 2 }
        if col >= COLS - finderSize && row >= ROWS - finderSize { return 3 }
        return -1
    }

    /// Display intensity (0...255) for a level 0...11. Spacing 23 keeps colours far apart for the camera.
    static func intensity(_ level: Int) -> Int { min(255, max(0, level)) * 23 }

    /// Pack frame bytes into per-cell (R,G,B) levels 0...11.
    static func packLevels(frame: [UInt8]) -> [Int] {
        // bits -> 10-bit groups -> 3 base-12 digits per cell
        var out = [Int]()
        out.reserveCapacity(dataCells * 3)
        var acc = 0, accBits = 0
        var byteIdx = 0
        func nextByte() -> Int {
            defer { byteIdx += 1 }
            return byteIdx < frame.count ? Int(frame[byteIdx]) : 0
        }
        while out.count < dataCells * 3 {
            while accBits < 10 && byteIdx < frame.count { acc = (acc << 8) | nextByte(); accBits += 8 }
            if accBits < 10 { acc <<= (10 - accBits); accBits = 10 }
            let shift = accBits - 10
            let v = (acc >> shift) & 0x3FF
            acc &= (shift == 0 ? 0 : ((1 << shift) - 1))
            accBits = shift
            out.append(v / 144); out.append((v / 12) % 12); out.append(v % 12)
        }
        return out
    }

    /// Inverse of packLevels. Returns nil if a cell value is out of range.
    static func unpackLevels(_ lv: [Int]) -> [UInt8]? {
        var bytes = [UInt8]()
        bytes.reserveCapacity(bytesPerFrame)
        var acc = 0, accBits = 0
        var i = 0
        while i + 2 < lv.count + 1, i < lv.count {
            let r = lv[i], g = i + 1 < lv.count ? lv[i + 1] : 0, b = i + 2 < lv.count ? lv[i + 2] : 0
            if r > 11 || g > 11 || b > 11 { return nil }
            let v = r * 144 + g * 12 + b
            if v > 1023 { return nil }
            acc = (acc << 10) | v; accBits += 10
            while accBits >= 8 {
                accBits -= 8
                bytes.append(UInt8((acc >> accBits) & 0xFF))
            }
            acc &= (accBits == 0 ? 0 : ((1 << accBits) - 1))
            i += 3
        }
        while bytes.count < bytesPerFrame { bytes.append(0) }
        return bytes
    }

    static func frameBytes(seq: Int, total: Int, chunk: Data) -> [UInt8] {
        var f = [UInt8]()
        f.append(contentsOf: magic)
        f.append(UInt8((seq >> 8) & 0xFF)); f.append(UInt8(seq & 0xFF))
        f.append(UInt8((total >> 8) & 0xFF)); f.append(UInt8(total & 0xFF))
        f.append(UInt8((chunk.count >> 8) & 0xFF)); f.append(UInt8(chunk.count & 0xFF))
        f.append(contentsOf: chunk)
        let c = crc32(Data(f))
        f.append(UInt8((c >> 24) & 0xFF)); f.append(UInt8((c >> 16) & 0xFF))
        f.append(UInt8((c >> 8) & 0xFF)); f.append(UInt8(c & 0xFF))
        while f.count < bytesPerFrame { f.append(0) }
        return f
    }

    static func assembleFrame(seq: Int, total: Int, chunk: Data) -> [Int] {
        packLevels(frame: frameBytes(seq: seq, total: total, chunk: chunk))
    }

    /// Control frame levels. Payload byte 0 is the type:
    /// 1=HELLO, 2=READY, 3=DONE, 4=ACK (missing-frame list).
    static func controlFrame(_ type: Int) -> [Int] {
        packLevels(frame: frameBytes(seq: 0xFFFF, total: 0xFFFF, chunk: Data([UInt8(type)])))
    }

    static func controlFrame(payload: Data) -> [Int] {
        packLevels(frame: frameBytes(seq: 0xFFFF, total: 0xFFFF, chunk: payload))
    }

    static func parseFrameLevels(_ cells: [Int]) -> (seq: Int, total: Int, chunk: Data)? {
        guard cells.count >= 30, let flat = unpackLevels(cells) else { return nil }
        guard flat.count >= 12, flat[0] == magic[0], flat[1] == magic[1] else { return nil }
        let seq = Int(flat[2]) << 8 | Int(flat[3])
        let total = Int(flat[4]) << 8 | Int(flat[5])
        let len = Int(flat[6]) << 8 | Int(flat[7])
        guard len <= payloadMax, total > 0 else { return nil }
        // Control frame: seq and total are both 0xFFFF, payload byte 0 is the type.
        // Types: 1 = HELLO, 2 = READY, 3 = DONE, 4 = ACK (list of missing frames).
        let isControl = (seq == 0xFFFF && total == 0xFFFF && len >= 1)
        guard isControl || seq < total else { return nil }
        let crcOff = 8 + len
        guard crcOff + 4 <= flat.count else { return nil }
        let want = UInt32(flat[crcOff]) << 24 | UInt32(flat[crcOff + 1]) << 16 | UInt32(flat[crcOff + 2]) << 8 | UInt32(flat[crcOff + 3])
        guard crc32(Data(Array(flat[0..<crcOff]))) == want else { return nil }
        return (seq, total, Data(flat[8..<8 + len]))
    }
}
