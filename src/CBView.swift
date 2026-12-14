import AppKit
import AVFoundation

// MARK: - Shared transfer build (compress, split, pack frames)

final class CBTransfer: NSObject {
    static let shared = CBTransfer()
    private(set) var frames: [[Int]] = []
    private(set) var frameCount = 0
    private(set) var capturedName = ""

    func prepare(url: URL, compress: Bool) throws {
        let raw = try Data(contentsOf: url)
        capturedName = url.lastPathComponent
        let stored: Data
        let wasZ: Bool
        if compress, let z = Zip.compress(raw), z.count < raw.count {
            stored = z; wasZ = true
        } else { stored = raw; wasZ = false }
        let header = Data("\(capturedName)|\((raw.count))|\(wasZ ? 1 : 0)|\(String(crc32(raw), radix: 16))".utf8)
        var stream = Data()
        stream.append(UInt8((header.count >> 8) & 0xFF)); stream.append(UInt8(header.count & 0xFF))
        stream.append(header); stream.append(stored)
        let total = max(1, (stream.count + CB.payloadMax - 1) / CB.payloadMax)
        guard total < 65536 else { throw NSError(domain: "Beam", code: 1, userInfo: [NSLocalizedDescriptionKey: "File too large for one burst (max ~100 MB)."]) }
        frames = []
        frames.reserveCapacity(total)
        for i in 0..<total {
            let s = i * CB.payloadMax
            let e = min(s + CB.payloadMax, stream.count)
            frames.append(CB.assembleFrame(seq: i, total: total, chunk: stream.subdata(in: s..<e)))
        }
        frameCount = total
    }
}

// MARK: - Send panel

final class CBSendPanel: NSView {
    private let dragCard = NSView()
    private let patternView = CBPatternView()
    private let status = makeLabel("Choose a file to burst", size: 18, weight: .medium, serif: true)
    private let sub = makeLabel("A colour-dot pattern carries the file, one frame at a time.", size: 12, color: BeamTheme.inkSoft)
    private let frameLabel = makeLabel("", size: 11, color: BeamTheme.inkFaint, mono: true)
    private let info = makeLabel("", size: 11, color: BeamTheme.inkSoft, mono: true)
    private let pickBtn = NSButton(title: "Choose File…", target: nil, action: nil)
    private let stopBtn = NSButton(title: "Stop", target: nil, action: nil)
    private var rightStack: NSStackView!
    private var idx = 0
    private var timer: Timer?
    private var patternSizeObs: [NSKeyValueObservation] = []

    override init(frame: NSRect) { super.init(frame: frame); build() }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        // Picker card (also a drop target)
        dragCard.wantsLayer = true
        dragCard.layer?.backgroundColor = BeamTheme.card.withAlphaComponent(0.6).cgColor
        dragCard.layer?.cornerRadius = 18
        dragCard.layer?.borderColor = BeamTheme.line.cgColor
        dragCard.layer?.borderWidth = 1.2
        dragCard.translatesAutoresizingMaskIntoConstraints = false
        dragCard.widthAnchor.constraint(equalToConstant: 380).isActive = true
        dragCard.heightAnchor.constraint(equalToConstant: 260).isActive = true

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "circle.grid.cross.fill", accessibilityDescription: nil)
        icon.contentTintColor = BeamTheme.accent
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        icon.translatesAutoresizingMaskIntoConstraints = false

        pickBtn.target = self; pickBtn.action = #selector(choose)
        pickBtn.bezelStyle = .rounded

        let dropHint = makeLabel("or drag a file here", size: 11, color: BeamTheme.inkFaint)

        let stack = NSStackView(views: [icon, status, sub, pickBtn, dropHint])
        stack.orientation = .vertical; stack.alignment = .centerX; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        dragCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: dragCard.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: dragCard.centerYAnchor),
        ])

        // Big pattern — fills the area so a camera can read it from far away.
        patternView.translatesAutoresizingMaskIntoConstraints = false
        patternView.widthAnchor.constraint(equalToConstant: 560).isActive = true
        patternView.heightAnchor.constraint(equalToConstant: 560).isActive = true
        patternView.isHidden = true

        stopBtn.target = self; stopBtn.action = #selector(stop)
        stopBtn.bezelStyle = .rounded

        let right = NSStackView(views: [makeLabel("Sending", size: 16, weight: .semibold, serif: true), info, frameLabel, stopBtn])
        right.orientation = .vertical; right.alignment = .leading; right.spacing = 8
        right.translatesAutoresizingMaskIntoConstraints = false
        right.isHidden = true
        self.rightStack = right

        let main = NSStackView(views: [dragCard, patternView, right])
        main.orientation = .horizontal; main.alignment = .top; main.spacing = 24
        main.translatesAutoresizingMaskIntoConstraints = false
        addSubview(main)
        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            main.topAnchor.constraint(equalTo: topAnchor),
        ])

        // Drag and drop
        registerForDraggedTypes([.fileURL])
        showPicker()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragCard.layer?.borderColor = BeamTheme.accent.cgColor
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        dragCard.layer?.borderColor = BeamTheme.line.cgColor
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dragCard.layer?.borderColor = BeamTheme.line.cgColor
        guard let providers = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                                     options: [.urlReadingFileURLsOnly: true]) as? [URL],
              let url = providers.first else { return false }
        load(fileURL: url)
        return true
    }

    private func showPicker() {
        dragCard.isHidden = false
        patternView.isHidden = true
        rightStack.isHidden = true
        status.stringValue = "Choose a file to burst"
    }

    @objc private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "Choose a file to send"
        panel.prompt = "Send"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(fileURL: url)
    }

    private func load(fileURL: URL) {
        do {
            try CBTransfer.shared.prepare(url: fileURL, compress: true)
            start()
        } catch {
            status.stringValue = "Failed: \(error.localizedDescription)"
        }
    }

    private func start() {
        dragCard.isHidden = true
        patternView.isHidden = false
        rightStack.isHidden = false
        idx = 0
        render()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 25.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.idx = (self.idx + 1) % max(1, CBTransfer.shared.frames.count)
            self.render()
        }
        let n = CBTransfer.shared.frameCount
        let bytes = max(0, n * CB.payloadMax)
        info.stringValue = "\(CBTransfer.shared.capturedName)\n\(n) frames × \(CB.payloadMax) bytes · 25 fps\n≈ \(bytes / 1024) KB on screen"
    }

    private func render() {
        let q = CBTransfer.shared.frames
        guard !q.isEmpty else { return }
        patternView.show(levels: q[idx])
        frameLabel.stringValue = "Frame \(idx + 1) of \(q.count)"
    }

    @objc private func stop() {
        timer?.invalidate(); timer = nil
        showPicker()
    }
}

// MARK: - Receive panel

final class CBReceivePanel: NSView {
    private let assembler = CBAssembler()
    private let scanner = MacQRScanner()
    private var cameraView: NSView!
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var running = false

    private let nameLabel = makeLabel("—", size: 12, color: BeamTheme.inkSoft)
    private let sizeLabel = makeLabel("—", size: 11, color: BeamTheme.inkSoft, mono: true)
    private let progress = NSProgressIndicator()
    private let progressLabel = makeLabel("0 / 0 frames", size: 11, color: BeamTheme.inkFaint, mono: true)
    private let statusLabel = makeLabel("Point the camera at a ColorBurst pattern.", size: 12, color: BeamTheme.inkSoft)
    private let savedLabel = makeLabel("", size: 12, weight: .semibold, color: BeamTheme.good)
    private let startBtn = NSButton(title: "Start Camera", target: nil, action: nil)
    private let resetBtn = NSButton(title: "Reset", target: nil, action: nil)
    private let revealBtn = NSButton(title: "Reveal in Finder", target: nil, action: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.refresh() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func onShow() { if !running { start() } }
    func onHide() { if running { stop() } }

    private func build() {
        cameraView = NSView()
        cameraView.wantsLayer = true
        cameraView.layer?.backgroundColor = NSColor.black.cgColor
        cameraView.layer?.cornerRadius = 12
        cameraView.translatesAutoresizingMaskIntoConstraints = false
        cameraView.widthAnchor.constraint(equalToConstant: 420).isActive = true
        cameraView.heightAnchor.constraint(equalToConstant: 420).isActive = true

        let title = makeLabel("Receiving", size: 18, weight: .semibold, serif: true)
        let metaStack = NSStackView()
        metaStack.orientation = .vertical; metaStack.alignment = .leading; metaStack.spacing = 4
        metaStack.addArrangedSubview(row("File", nameLabel))
        metaStack.addArrangedSubview(row("Size", sizeLabel))
        progress.style = .bar; progress.isIndeterminate = false
        progress.minValue = 0; progress.maxValue = 1
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.widthAnchor.constraint(equalToConstant: 240).isActive = true
        savedLabel.isHidden = true
        revealBtn.isHidden = true
        revealBtn.bezelStyle = .rounded
        revealBtn.target = self; revealBtn.action = #selector(reveal)
        startBtn.bezelStyle = .rounded
        startBtn.target = self; startBtn.action = #selector(toggle)
        resetBtn.bezelStyle = .rounded
        resetBtn.target = self; resetBtn.action = #selector(reset)
        let btns = NSStackView(views: [startBtn, resetBtn])
        btns.orientation = .horizontal; btns.spacing = 8

        let right = NSStackView(views: [title, metaStack, statusLabel, progress, progressLabel, savedLabel, revealBtn, btns])
        right.orientation = .vertical; right.alignment = .leading; right.spacing = 10
        right.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.maximumNumberOfLines = 2

        let main = NSStackView(views: [cameraView, right])
        main.orientation = .horizontal; main.alignment = .top; main.spacing = 24
        main.translatesAutoresizingMaskIntoConstraints = false
        addSubview(main)
        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            main.topAnchor.constraint(equalTo: topAnchor),
        ])
    }

    private func row(_ k: String, _ v: NSTextField) -> NSView {
        let key = makeLabel(k, size: 11, weight: .semibold, color: BeamTheme.inkFaint)
        key.widthAnchor.constraint(equalToConstant: 60).isActive = true
        let s = NSStackView(views: [key, v])
        s.orientation = .horizontal; s.spacing = 8
        return s
    }

    @objc private func toggle() { running ? stop() : start() }

    private func start() {
        assembler.reset()
        scanner.onCode = { (_: String) in }
        if previewLayer == nil {
            let pl = AVCaptureVideoPreviewLayer(session: scanner.session)
            pl.videoGravity = AVLayerVideoGravity.resizeAspectFill
            cameraView.layer?.addSublayer(pl)
            previewLayer = pl
        }
        scanner.start()
        running = true
        startBtn.title = "Stop"
        attachPixelOutput()
    }

    private func stop() {
        scanner.stop()
        running = false
        startBtn.title = "Start Camera"
        detachPixelOutput()
    }

    @objc private func reset() { assembler.reset(); refresh() }

    @objc private func reveal() {
        if let u = assembler.savedURL { NSWorkspace.shared.activateFileViewerSelecting([u]) }
    }

    private func refresh() {
        previewLayer?.frame = cameraView.bounds
        if let m = assembler.meta {
            nameLabel.stringValue = m.name
            sizeLabel.stringValue = Fmt.bytes(Int64(m.origSize))
        } else { nameLabel.stringValue = "—"; sizeLabel.stringValue = "—" }
        progress.maxValue = Double(max(assembler.totalFrames, 1))
        progress.doubleValue = Double(assembler.receivedCount)
        progressLabel.stringValue = "\(assembler.receivedCount) / \(assembler.totalFrames) frames"
        if assembler.done {
            statusLabel.stringValue = "Complete."
            savedLabel.stringValue = "Saved: \(assembler.savedURL?.lastPathComponent ?? "")"
            savedLabel.isHidden = false; revealBtn.isHidden = false
        } else if let e = assembler.errorText {
            statusLabel.stringValue = e
        } else if assembler.meta != nil {
            statusLabel.stringValue = "Receiving… keep the pattern in frame."
        } else {
            statusLabel.stringValue = "Waiting for a ColorBurst pattern…"
        }
    }

    private var pixelOutput: AVCaptureVideoDataOutput?
    private func attachPixelOutput() {
        guard pixelOutput == nil else { return }
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: DispatchQueue.global(qos: .userInteractive))
        if scanner.session.canAddOutput(out) { scanner.session.addOutput(out) }
        pixelOutput = out
    }
    private func detachPixelOutput() {
        if let out = pixelOutput { scanner.session.removeOutput(out) }
        pixelOutput = nil
    }
}

extension CBReceivePanel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let stride = rowBytes
        let ptr = UnsafeRawBufferPointer(start: base, count: stride * h)
        if let parsed = CBDecoder.decodeBGRA(data: ptr, w: w, h: h, stride: stride) {
            DispatchQueue.main.async { [weak self] in self?.assembler.ingest(parsed) }
        }
    }
}

// MARK: - Assembler

final class CBAssembler {
    struct Meta { var name: String; var origSize: Int; var wasZ: Bool; var crc: UInt32 }
    private(set) var meta: Meta?
    private(set) var totalFrames = 0
    private(set) var receivedCount = 0
    private(set) var done = false
    private(set) var savedURL: URL?
    var errorText: String?

    private var chunks: [Int: Data] = [:]

    func reset() {
        meta = nil; totalFrames = 0; receivedCount = 0; done = false; savedURL = nil; errorText = nil; chunks = [:]
    }

    func ingest(_ p: (seq: Int, total: Int, chunk: Data)) {
        guard !done else { return }
        if totalFrames == 0 { totalFrames = p.total }
        if chunks[p.seq] == nil { chunks[p.seq] = p.chunk; receivedCount = chunks.count }
        tryFinish()
    }

    private func tryFinish() {
        guard totalFrames > 0, chunks.count == totalFrames else { return }
        var stream = Data()
        for i in 0..<totalFrames { guard let c = chunks[i] else { return }; stream.append(c) }
        guard stream.count >= 2 else { return }
        let hl = Int(stream[0]) << 8 | Int(stream[1])
        guard stream.count >= 2 + hl else { return }
        let hdr = Array(stream[2..<(2 + hl)])
        guard let hs = String(bytes: hdr, encoding: .utf8) else { return }
        let parts = hs.split(separator: "|")
        guard parts.count >= 4, let orig = Int(parts[1]), let crc = UInt32(parts[3], radix: 16) else { return }
        let wasZ = parts[2] == "1"
        meta = Meta(name: String(parts[0]), origSize: orig, wasZ: wasZ, crc: crc)
        let stored = stream.subdata(in: (2 + hl)..<stream.count)
        let raw: Data
        if wasZ {
            guard let d = Zip.decompress(stored, expected: orig) else { errorText = "Unpack failed"; return }
            raw = d
        } else { raw = stored }
        if crc32(raw) != crc { errorText = "Checksum mismatch"; return }
        guard let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        let out = dir.appendingPathComponent(String((meta!.name as NSString).lastPathComponent))
        do { try raw.write(to: out); savedURL = out; done = true }
        catch { errorText = error.localizedDescription }
    }
}
