import Foundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import AVFoundation
import Combine

// MARK: - Frame protocol

enum BeamFrame {
    static let magic = "B"
    static let version = "1"
    static let chunkSize = 700

    struct Meta {
        var name: String
        var size: Int64
        var chunks: Int
        var chunkSize: Int
        var crc32: UInt32
    }

    static func metaString(_ m: Meta) -> String {
        let safeName = m.name.replacingOccurrences(of: "|", with: "_")
        return "\(magic)|\(version)|M|\(safeName)|\(m.size)|\(m.chunks)|\(m.chunkSize)|\(String(m.crc32, radix: 16))"
    }

    static func dataString(index: Int, total: Int, payload: Data) -> String {
        let b64 = payload.base64EncodedString()
        return "\(magic)|\(version)|D|\(index)|\(total)|\(b64)"
    }

    static func parse(_ text: String) -> Parsed? {
        let parts = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, parts[0] == magic, parts[1] == version else { return nil }
        if parts[2] == "M" {
            guard parts.count >= 8 else { return nil }
            let name = parts[3]
            guard let size = Int64(parts[4]), let chunks = Int(parts[5]), let cs = Int(parts[6]),
                  let crc = UInt32(parts[7], radix: 16) else { return nil }
            return .meta(Meta(name: name, size: size, chunks: chunks, chunkSize: cs, crc32: crc))
        } else if parts[2] == "D" {
            guard parts.count >= 6 else { return nil }
            guard let idx = Int(parts[3]), let total = Int(parts[4]) else { return nil }
            guard let payload = Data(base64Encoded: parts[5]) else { return nil }
            return .data(index: idx, total: total, payload: payload)
        }
        return nil
    }

    enum Parsed {
        case meta(Meta)
        case data(index: Int, total: Int, payload: Data)
    }
}

// MARK: - CRC32

func crc32Old(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFFFFFF
    for byte in data {
        var c = crc ^ UInt32(byte)
        for _ in 0..<8 {
            if c & 1 == 1 { c = (c >> 1) ^ 0xEDB88320 } else { c >>= 1 }
        }
        crc = c
    }
    return crc ^ 0xFFFFFFFF
}

// MARK: - QR generation

enum QRGen {
    static func image(for text: String, scale: CGFloat = 8) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("L", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: transformed)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

// MARK: - File chunking

struct ChunkedFile {
    let url: URL
    let name: String
    let data: Data
    let meta: BeamFrame.Meta
    let frames: [String] // meta repeated + data frames
}

enum FileChunker {
    static func chunk(url: URL) throws -> ChunkedFile {
        let data = try Data(contentsOf: url)
        let name = url.lastPathComponent
        let crc = crc32Old(data)
        let chunkSize = BeamFrame.chunkSize
        let total = (data.count + chunkSize - 1) / chunkSize
        let safeTotal = max(total, 1)
        let meta = BeamFrame.Meta(name: name, size: Int64(data.count), chunks: safeTotal, chunkSize: chunkSize, crc32: crc)
        var frames: [String] = []
        // repeat meta a few times so receiver catches it
        for _ in 0..<4 { frames.append(BeamFrame.metaString(meta)) }
        for i in 0..<safeTotal {
            let start = i * chunkSize
            let end = min(start + chunkSize, data.count)
            let slice = data.subdata(in: start..<end)
            frames.append(BeamFrame.dataString(index: i, total: safeTotal, payload: slice))
        }
        return ChunkedFile(url: url, name: name, data: data, meta: meta, frames: frames)
    }
}

// MARK: - Assembler (receiver)

final class FrameAssembler: ObservableObject {
    @Published var meta: BeamFrame.Meta?
    @Published var received: Set<Int> = []
    @Published var total: Int = 0
    @Published var done: Bool = false
    @Published var savedURL: URL?
    @Published var error: String?

    private var chunks: [Int: Data] = [:]
    private var metaReceived = false

    func reset() {
        meta = nil; received = []; total = 0; done = false; savedURL = nil; error = nil
        chunks = [:]; metaReceived = false
    }

    func ingest(_ text: String) {
        guard let parsed = BeamFrame.parse(text) else { return }
        switch parsed {
        case .meta(let m):
            if !metaReceived {
                meta = m
                total = m.chunks
                metaReceived = true
            }
        case .data(let index, let total, let payload):
            if self.total == 0 { self.total = total }
            if index >= 0 && index < total {
                if chunks[index] == nil {
                    chunks[index] = payload
                    received.insert(index)
                }
            }
            checkComplete()
        }
    }

    private func checkComplete() {
        guard let m = meta else { return }
        guard chunks.count == m.chunks else { return }
        // reassemble
        var data = Data()
        for i in 0..<m.chunks {
            guard let c = chunks[i] else { return }
            data.append(c)
        }
        if data.count != Int(m.size) {
            // maybe padding; trim
            if data.count >= Int(m.size) {
                data = data.prefix(Int(m.size))
            } else {
                return
            }
        }
        let got = crc32Old(data)
        if got != m.crc32 {
            error = "Checksum mismatch"
            return
        }
        // save
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        let url = dir.appendingPathComponent(m.name)
        do {
            try data.write(to: url)
            savedURL = url
            done = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Camera scanner (macOS)

final class MacQRScanner: NSObject, ObservableObject, AVCaptureMetadataOutputObjectsDelegate {
    let session = AVCaptureSession()
    private let output = AVCaptureMetadataOutput()
    var onCode: ((String) -> Void)?

    func start() {
        guard let device = AVCaptureDevice.default(for: .video) else { return }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            if session.canAddInput(input) { session.addInput(input) }
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
                output.metadataObjectTypes = [.qr]
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.startRunning()
            }
        } catch { }
    }

    func stop() { session.stopRunning() }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        for obj in metadataObjects {
            if let readable = obj as? AVMetadataMachineReadableCodeObject, let s = readable.stringValue {
                onCode?(s)
            }
        }
    }
}