import AppKit
import AVFoundation

// MARK: - Shared transfer build (compress, split, pack frames)

final class CBTransfer: NSObject {
    static let shared = CBTransfer()
    private(set) var frames: [[Int]] = []
    private(set) var frameCount = 0
    private(set) var capturedName = ""
    private(set) var sessionID: UInt16 = 0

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
        sessionID = UInt16.random(in: 1..<0xFFFF)
    }
}

/// Two-way light link between the sender panel and the receiver panel.
/// The receiver flashes ACK/DONE patterns; the sender reads them and
/// re-sends only the frames the receiver missed (selective repeat).
final class CBLink {
    static let shared = CBLink()
    /// READY seen: start the file stream.
    var onReady: (() -> Void)?
    /// ACK seen: payload is [4][session u16][total u16][bitmap bytes...] where
    /// a set bit means the receiver is STILL MISSING that frame.
    var onAck: ((Data) -> Void)?
    /// DONE seen: receiver has every frame; stop sending.
    var onDone: (() -> Void)?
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
    private var phase: Phase = .waiting
    private var phaseTime = Date()
    private var helloTimer: Timer?
    private var controlStartedAt = Date()
    private var missing: Set<Int> = []
    private var ackBitmaps: [[Int]] = []
    private var phase2Timer: Timer?
    private var sendScanner: MacQRScanner!
    private var sendPixelOutput: AVCaptureVideoDataOutput?
    private var phase2LastAck = Date.distantPast
    private var phase2SeenAny = false
    enum Phase { case waiting, locked, sending }

    override init(frame: NSRect) { super.init(frame: frame); build()
        CBLink.shared.onReady = { [weak self] in self?.onReadySeen() }
        CBLink.shared.onAck = { [weak self] d in self?.onAckSeen(d) }
        CBLink.shared.onDone = { [weak self] in self?.onDoneSeen() } }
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

        let stack = NSStackView(views: [icon, status, sub, dropHint])
        stack.orientation = .vertical; stack.alignment = .centerX; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        dragCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: dragCard.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: dragCard.centerYAnchor),
        ])

        // The button is a direct child of the card, below the labels, with a fixed size.
        pickBtn.translatesAutoresizingMaskIntoConstraints = false
        pickBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 190).isActive = true
        pickBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        dragCard.addSubview(pickBtn)
        NSLayoutConstraint.activate([
            pickBtn.centerXAnchor.constraint(equalTo: dragCard.centerXAnchor),
            pickBtn.topAnchor.constraint(equalTo: sub.bottomAnchor, constant: 12),
        ])

        // Big pattern — fills the area so a camera can read it from far away.
        patternView.translatesAutoresizingMaskIntoConstraints = false
        patternView.widthAnchor.constraint(equalToConstant: 560).isActive = true
        patternView.heightAnchor.constraint(equalToConstant: 560).isActive = true
        patternView.isHidden = true

        stopBtn.target = self; stopBtn.action = #selector(stop)
        stopBtn.bezelStyle = .rounded

        let infoHint = makeLabel("Two-way link: the camera under this window reads the other screen.\nKeep both screens facing each other.", size: 11, color: BeamTheme.inkFaint)
        infoHint.maximumNumberOfLines = 3

        let right = NSStackView(views: [makeLabel("Sending", size: 16, weight: .semibold, serif: true), info, frameLabel, infoHint, stopBtn])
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

        // Any click on the card (except on the button itself) goes to this panel,
    // so labels in the card can never eat the click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let hit, !dragCard.isHidden, hit !== pickBtn else { return hit }
        var v: NSView? = hit
        while let cur = v {
            if cur === dragCard { return self }
            v = cur.superview
        }
        return hit
    }

    // Clicking anywhere on the card also opens the file picker.
    override func mouseDown(with event: NSEvent) {
        if dragCard.isHidden == false {
            choose()
        } else {
            super.mouseDown(with: event)
        }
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

    // Phase 1: show the HELLO attention pattern until the receiver answers READY.
    // Phase 1: show the HELLO pattern until the receiver answers READY.
    // The sender camera keeps watching the other screen, so READY/ACK/DONE
    // can all be read back. If no answer arrives in 4 s, start anyway.
    private func startHelloLoop() {
        timer?.invalidate(); timer = nil
        phase2LastAck = .distantPast; phase2SeenAny = false
        patternView.show(levels: CB.controlFrame(payload: Data([1, UInt8((CBTransfer.shared.sessionID >> 8) & 0xFF), UInt8(CBTransfer.shared.sessionID & 0xFF)])))
        startSenderCamera()
        helloTimer?.invalidate()
        frameLabel.stringValue = "Shown: ATTENTION pattern — now point the receiver camera here."
        helloTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: false) { [weak self] _ in
            self?.onReadySeen()
        }
    }

    private func startSenderCamera() {
        if sendScanner == nil {
            sendScanner = MacQRScanner()
            sendScanner.onCode = { (_: String) in }
        }
        sendScanner.start()
        guard sendPixelOutput == nil else { return }
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: DispatchQueue.global(qos: .userInteractive))
        if sendScanner.session.canAddOutput(out) { sendScanner.session.addOutput(out) }
        sendPixelOutput = out
    }

    private func stopSenderCamera() {
        sendScanner?.stop()
        if let out = sendPixelOutput { sendScanner?.session.removeOutput(out) }
        sendPixelOutput = nil
    }

    // Phase 2: the receiver saw us and flashed READY. Start the file now.
    private func onReadySeen() {
        guard phase == .waiting else { return }
        phase = .locked
        phaseTime = Date()
        helloTimer?.invalidate(); helloTimer = nil
        controlStartedAt = Date()
        missing = Set(0..<CBTransfer.shared.frameCount)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 25.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.advanceFrame()
        }
        render()
        frameLabel.stringValue = "Locked! Sending — hold still, do not move."
    }

    // Selective-repeat cursor: cycle every frame once, then again over the
    // frames the receiver says it still needs (from its ACK bitmaps).
    private func advanceFrame() {
        let total = CBTransfer.shared.frameCount
        guard total > 0 else { return }
        if idx <= total {
            idx += 1
            if idx <= total { render(); return }
        }
        // First pass done above (idx == total+1). Re-send only missing frames.
        if missing.isEmpty && phase2SeenAny { renderDone(); return }
        if phase2SeenAny {
            let first = missing.sorted().first
            if let f = first {
                idx = f
                render()
                frameLabel.stringValue = "Re-sending missing frame \(f + 1) of \(total) — hold still, do not move."
                return
            }
        }
        // No ACK info yet: wait quietly, then loop once more.
        idx = 0
        render()
    }

    private func renderDone() {
        patternView.show(levels: CB.controlFrame(3))
        frameLabel.stringValue = "Receiver has every frame. Transfer complete."
        timer?.invalidate(); timer = nil
        phase = .sending
    }

    // ACK parse state: chunk i of the bitmap arrives across several patterns.
    private var ackChunks: [Int: Data] = [:]
    private var ackChunkCount = 0
    private var ackSessionSeen: UInt16 = 0
    private var ackTotalSeen = 0

    // Receiver answered with an ACK chunk. Each pattern carries one chunk:
    // [0]=4, [1...2]=session, [3...4]=total, [5]=chunk index, [6]=chunk count,
    // [7...]=bitmap slice for that chunk. A set bit means: receiver still needs it.
    private func onAckSeen(_ data: Data) {
        let b = [UInt8](data)
        guard b.count >= 7, b[0] == 4 else { return }
        let sess = (UInt16(b[1]) << 8) | UInt16(b[2])
        guard sess == CBTransfer.shared.sessionID else { return }
        let total = Int(b[3]) << 8 | Int(b[4])
        guard total == CBTransfer.shared.frameCount else { return }
        let idx = Int(b[5]), cnt = Int(b[6])
        guard cnt > 0, idx >= 0, idx < cnt else { return }
        if ackSessionSeen != sess || ackTotalSeen != total {
            ackChunks = [:]; ackSessionSeen = sess; ackTotalSeen = total
        }
        ackChunkCount = cnt
        ackChunks[idx] = Data(b.dropFirst(7))
        phase2LastAck = Date()
        phase2SeenAny = true
        reassembleAck(total: total)
    }

    private func reassembleAck(total: Int) {
        guard ackChunks.count == ackChunkCount, ackChunkCount > 0 else { return }
        var bits: [UInt8] = []
        for i in 0..<ackChunkCount {
            guard let d = ackChunks[i] else { return }
            bits.append(contentsOf: d)
        }
        var m = Set<Int>()
        for i in 0..<total {
            let byte = i / 8 < bits.count ? bits[i / 8] : 0
            if (byte >> (7 - (i % 8))) & 1 == 1 { m.insert(i) }
        }
        missing = m
        frameLabel.stringValue = "Receiver still needs \(m.count) frames. Re-sending only those — hold still."
    }

    private func onDoneSeen() {
        timer?.invalidate(); timer = nil
        patternView.show(levels: CB.controlFrame(3))
        frameLabel.stringValue = "Receiver confirmed: complete."
        phase = .sending
    }

    private func start() {
        dragCard.isHidden = true
        patternView.isHidden = false
        rightStack.isHidden = false
        idx = 0
        phase = .waiting
        phaseTime = Date()
        startHelloLoop()
        let n = CBTransfer.shared.frameCount
        let bytes = max(0, n * CB.payloadMax)
        info.stringValue = "\(CBTransfer.shared.capturedName)\n\(n) frames × \(CB.payloadMax) bytes\n≈ \(bytes / 1024) KB on screen"
        frameLabel.stringValue = "Waiting for the receiver to lock on…"
    }

    private func render() {
        let q = CBTransfer.shared.frames
        guard !q.isEmpty, idx >= 0, idx < q.count else { return }
        patternView.show(levels: q[idx])
        if phase == .locked {
            frameLabel.stringValue = "Sending frame \(idx + 1) of \(q.count) — hold still, do not move."
        }
    }

    @objc private func stop() {
        timer?.invalidate(); timer = nil
        helloTimer?.invalidate(); helloTimer = nil
        phase2Timer?.invalidate(); phase2Timer = nil
        stopSenderCamera()
        phase = .waiting
        CBLink.shared.onReady = nil
        CBLink.shared.onAck = nil
        CBLink.shared.onDone = nil
        showPicker()
    }
}

extension CBSendPanel: AVCaptureVideoDataOutputSampleBufferDelegate {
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
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if parsed.seq == 0xFFFF, parsed.total == 0xFFFF, !parsed.chunk.isEmpty {
                    let t = parsed.chunk[parsed.chunk.startIndex]
                    if t == 2 { CBLink.shared.onReady?() }
                    else if t == 4 { self.onAckSeen(parsed.chunk) }
                    else if t == 3 { self.onDoneSeen() }
                }
            }
        }
    }
}

// MARK: - Receive panel

final class CBReceivePanel: NSView {
    private let assembler = CBAssembler()
    private let scanner = MacQRScanner()
    private var cameraView: NSView!
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var running = false
    private var lockTimer: Timer?
    private var ackTimer: Timer?
    private var ackFlip = false
    private var lockedAt = Date()
    private var phase: RPhase = .idle
    private let readyView = CBPatternView()

    enum RPhase { case idle, scanning, flashingReady }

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

        readyView.translatesAutoresizingMaskIntoConstraints = false
        readyView.widthAnchor.constraint(equalToConstant: 120).isActive = true
        readyView.heightAnchor.constraint(equalToConstant: 120).isActive = true
        readyView.isHidden = true

        let main = NSStackView(views: [cameraView, readyView, right])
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
        phase = .scanning
        lockedAt = Date()
        lockTimer?.invalidate()
        lockTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.phase == .scanning, !self.assembler.done,
               self.assembler.totalFrames > 0, self.assembler.receivedCount >= self.assembler.totalFrames {
                self.phase = .flashingReady
                self.lockTimer?.invalidate()
                self.showPattern(2)
            }
        }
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
        lockTimer?.invalidate(); lockTimer = nil
        stopAckLoop()
        phase = .idle
        hidePattern()
        startBtn.title = "Start Camera"
        detachPixelOutput()
    }

    private func showPattern(_ type: Int) {
        readyView.show(levels: CB.controlFrame(type))
        readyView.isHidden = false
    }
    private func showPatternBytes(_ payload: Data) {
        readyView.show(levels: CB.controlFrame(payload: payload))
        readyView.isHidden = false
    }
    private func hidePattern() { readyView.isHidden = true }

    // ACK pattern payloads. Each pattern carries one chunk:
    // [0]=4, [1...2]=session, [3...4]=total, [5]=chunk index, [6]=chunk count, [7...]=bitmap slice.
    private func ackPayloads() -> [Data] {
        guard assembler.totalFrames > 0 else { return [] }
        let total = assembler.totalFrames
        let bitmapLen = (total + 7) / 8
        var bits = [UInt8](repeating: 0, count: bitmapLen)
        for i in 0..<total where !assembler.has(i) { bits[i / 8] |= (1 << (7 - (i % 8))) }
        let sliceSize = CB.payloadMax - 7
        let count = (bitmapLen + sliceSize - 1) / sliceSize
        var out: [Data] = []
        for c in 0..<count {
            var p = Data([4])
            p.append(UInt8((assembler.sessionID >> 8) & 0xFF)); p.append(UInt8(assembler.sessionID & 0xFF))
            p.append(UInt8((total >> 8) & 0xFF)); p.append(UInt8(total & 0xFF))
            p.append(UInt8(c)); p.append(UInt8(count))
            let start = c * sliceSize
            let end = min(start + sliceSize, bitmapLen)
            p.append(contentsOf: bits[start..<end])
            out.append(p)
        }
        return out
    }

    private func startAckLoop() {
        ackTimer?.invalidate()
        let payloads = ackPayloads()
        guard !payloads.isEmpty else { return }
        var flip = false
        ackTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            guard let self else { return }
            let list = self.ackPayloads()
            guard !list.isEmpty else { return }
            let p = list[flip ? 1 % list.count : 0]
            self.showPatternBytes(p)
            flip.toggle()
        }
        ackFlip = flip
    }

    private func stopAckLoop() {
        ackTimer?.invalidate(); ackTimer = nil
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
        } else if assembler.totalFrames > 0 {
            let gap = Date().timeIntervalSince(assembler.lastNewFrameAt)
            if gap > 2.5 {
                statusLabel.stringValue = "Paused — you moved away. Point the camera at the pattern again. Nothing is lost; it will continue."
            } else {
                statusLabel.stringValue = "Receiving… keep the pattern in frame."
            }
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
        guard running else { return }
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let stride = rowBytes
        let ptr = UnsafeRawBufferPointer(start: base, count: stride * h)
        if let parsed = CBDecoder.decodeBGRA(data: ptr, w: w, h: h, stride: stride) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if parsed.seq == 0xFFFF, parsed.total == 0xFFFF, parsed.chunk.count >= 1 {
                    let t = parsed.chunk[parsed.chunk.startIndex]
                    if t == 1, self.phase == .scanning {
                        // HELLO: sender is ready. Learn its sessions id if present.
                        if parsed.chunk.count >= 3 {
                            let b = [UInt8](parsed.chunk)
                            self.assembler.setSession((UInt16(b[1]) << 8) | UInt16(b[2]))
                        }
                        CBLink.shared.onReady?()
                        if self.assembler.receivedCount == 0 {
                            self.phase = .flashingReady
                            self.lockTimer?.invalidate()
                            self.showPattern(2)
                            self.startAckLoop()
                        }
                    } else if t == 3 {
                        self.stopAckLoop()
                        self.hidePattern()
                    }
                } else {
                    self.assembler.ingest(parsed)
                    if self.phase == .scanning, self.assembler.totalFrames > 0 {
                        self.phase = .flashingReady
                        self.lockTimer?.invalidate()
                        self.showPattern(2)
                        self.startAckLoop()
                    }
                    if self.assembler.done {
                        self.stopAckLoop()
                        self.showPattern(3)
                        CBLink.shared.onDone?()
                    }
                }
            }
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
    /// Time of the last *new* frame. The UI uses this to show Paused vs Receiving.
    private(set) var lastNewFrameAt = Date.distantPast
    private(set) var lastFrameAt = Date.distantPast

    private(set) var sessionID: UInt16 = 0
    private var chunks: [Int: Data] = [:]

    func setSession(_ s: UInt16) { sessionID = s }

    func reset() {
        meta = nil; totalFrames = 0; receivedCount = 0; done = false; savedURL = nil; errorText = nil; chunks = [:]
        lastNewFrameAt = .distantPast; lastFrameAt = .distantPast
    }

    func has(_ i: Int) -> Bool { chunks[i] != nil }

    func ingest(_ p: (seq: Int, total: Int, chunk: Data)) {
        guard !done else { return }
        lastFrameAt = Date()
        if totalFrames == 0 { totalFrames = p.total }
        if chunks[p.seq] == nil {
            chunks[p.seq] = p.chunk; receivedCount = chunks.count; lastNewFrameAt = Date()
        }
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
