import Foundation

// CRC32 (fast table)
private let crcTable: [UInt32] = {
    var t = [UInt32](repeating: 0, count: 256)
    for i in 0..<256 {
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1 != 0) ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        t[i] = c
    }
    return t
}()
func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFFFFFF
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
        for b in raw { crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
    }
    return crc ^ 0xFFFFFFFF
}
func crc32(_ bytes: [UInt8]) -> UInt32 {
    var crc: UInt32 = 0xFFFFFFFF
    for b in bytes { crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
    return crc ^ 0xFFFFFFFF
}

// libcompression wrapper. Symbols are dlsym-loaded so no extra link flags are needed.
private enum CompSym {
    static let lib = dlopen("/usr/lib/libcompression.dylib", RTLD_NOW)!
    typealias InitFn = @convention(c) (UnsafeMutableRawPointer, Int32, Int32) -> Int32
    typealias ProcessFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    typealias DestroyFn = @convention(c) (UnsafeMutableRawPointer) -> Void
    static let initFn: InitFn = unsafeBitCast(dlsym(lib, "compression_stream_init"), to: InitFn.self)
    static let processFn: ProcessFn = unsafeBitCast(dlsym(lib, "compression_stream_process"), to: ProcessFn.self)
    static let destroyFn: DestroyFn = unsafeBitCast(dlsym(lib, "compression_stream_destroy"), to: DestroyFn.self)
}
struct CS { var dst_ptr: UnsafeMutablePointer<UInt8>?; var dst_size: Int; var src_ptr: UnsafePointer<UInt8>?; var src_size: Int; var state: UnsafeMutableRawPointer? }

enum Zip {
    static func compress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = CS(dst_ptr: nil, dst_size: 0, src_ptr: nil, src_size: 0, state: nil)
        guard CompSym.initFn(&stream, 0 /*ENCODE*/, 0x205 /*ZLIB*/) == 0 else { return nil }
        defer { CompSym.destroyFn(&stream) }
        var out = Data()
        let cap = 64 * 1024
        var buf = [UInt8](repeating: 0, count: cap)
        let srcPtr = data.withUnsafeBytes { $0.bindMemory(to: UInt8.self).baseAddress! }
        stream.src_ptr = UnsafePointer(srcPtr)
        stream.src_size = data.count
        var dstPtr = buf.withUnsafeMutableBufferPointer { $0.baseAddress!.advanced(by: 0) }
        _ = dstPtr
        // We must drive process loops with a stable buffer address.
        return buf.withUnsafeMutableBufferPointer { bp -> Data? in
            var status: Int32 = 0
            var guardCount = 0
            while status != 1 /*END*/ {
                guardCount += 1
                if guardCount > 100000 { return nil }
                let beforeSrc = stream.src_size
                let beforeDst = stream.dst_size
                stream.dst_ptr = bp.baseAddress
                stream.dst_size = cap
                let flags: Int32 = (stream.src_size == 0) ? 1 : 0
                status = CompSym.processFn(&stream, flags)
                if status == -1 { return nil }
                let produced = cap - stream.dst_size
                if produced > 0 {
                    out.append(contentsOf: bp[0..<produced])
                }
                let consumed = beforeSrc - stream.src_size
                if status == 0 && consumed == 0 && produced == 0 && flags == 0 { return nil }
                if stream.src_size == 0 && status != 1 {
                    // loop again with FINALIZE until END
                    continue
                }
                _ = beforeDst
            }
            return out
        }
    }

    static func decompress(_ data: Data, expected: Int) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = CS(dst_ptr: nil, dst_size: 0, src_ptr: nil, src_size: 0, state: nil)
        guard CompSym.initFn(&stream, 1 /*DECODE*/, 0x205 /*ZLIB*/) == 0 else { return nil }
        defer { CompSym.destroyFn(&stream) }
        var out = Data()
        let cap = 64 * 1024
        var buf = [UInt8](repeating: 0, count: cap)
        let srcPtr = data.withUnsafeBytes { $0.bindMemory(to: UInt8.self).baseAddress! }
        stream.src_ptr = UnsafePointer(srcPtr)
        stream.src_size = data.count
        return buf.withUnsafeMutableBufferPointer { bp -> Data? in
            var status: Int32 = 0
            var guardCount = 0
            while status != 1 {
                guardCount += 1
                if guardCount > 1000000 { return nil }
                stream.dst_ptr = bp.baseAddress
                stream.dst_size = cap
                let flags: Int32 = 1
                status = CompSym.processFn(&stream, flags)
                if status == -1 { return nil }
                let produced = cap - stream.dst_size
                if produced > 0 { out.append(contentsOf: bp[0..<produced]) }
                if expected > 0 && out.count >= expected { break }
            }
            return out
        }
    }
}