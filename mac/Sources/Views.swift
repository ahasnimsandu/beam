import AppKit
import AVFoundation

final class AppController: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var sendView = CBSendPanel()
    private var receiveView = CBReceivePanel()
    private var tabSend = NSButton()
    private var tabReceive = NSButton()
    private var contentHost = NSView()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        buildWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        switchTab(0)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1024, height: 880),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Beam"
        window.backgroundColor = BeamTheme.bgTop
        window.minSize = NSSize(width: 760, height: 640)
        window.center()

        let bg = GradientView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = bg

        // Header
        let title = makeLabel("Beam", size: 26, weight: .semibold, serif: true)
        let sub = makeLabel("Share files through a colour-dot pattern. No QR, no network.", size: 12.5, color: BeamTheme.inkSoft)
        let titleStack = NSStackView(views: [title, sub])
        titleStack.orientation = .vertical; titleStack.alignment = .leading; titleStack.spacing = 2

        let logo = NSImageView()
        logo.image = NSImage(systemSymbolName: "circle.grid.cross.fill", accessibilityDescription: nil)
        logo.contentTintColor = BeamTheme.accent
        logo.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 26, weight: .semibold)

        let header = NSStackView(views: [logo, titleStack])
        header.orientation = .horizontal; header.alignment = .centerY; header.spacing = 12

        // Tabs
        configureTab(tabSend, title: "Send", symbol: "arrow.up.circle.fill")
        configureTab(tabReceive, title: "Receive", symbol: "arrow.down.circle.fill")
        tabSend.target = self; tabSend.action = #selector(tabSendClicked)
        tabReceive.target = self; tabReceive.action = #selector(tabReceiveClicked)
        let tabs = NSStackView(views: [tabSend, tabReceive])
        tabs.orientation = .horizontal; tabs.spacing = 8; tabs.alignment = .centerY

        let top = NSStackView(views: [header, NSView(), tabs])
        top.orientation = .horizontal; top.alignment = .centerY
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // rebuild top with spacer
        top.setViews([header, spacer, tabs], in: .leading)

        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentHost.wantsLayer = true

        let main = NSStackView(views: [top, contentHost])
        main.orientation = .vertical; main.alignment = .leading; main.spacing = 16
        main.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(main)
        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 28),
            main.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -28),
            main.topAnchor.constraint(equalTo: bg.topAnchor, constant: 24),
            main.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -20),
            top.widthAnchor.constraint(equalTo: main.widthAnchor),
            contentHost.widthAnchor.constraint(equalTo: main.widthAnchor),
        ])
        contentHost.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    private func configureTab(_ b: NSButton, title: String, symbol: String) {
        b.title = title
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.cornerRadius = 12
        b.layer?.cornerCurve = .continuous
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            b.image = img; b.imagePosition = .imageLeading; b.imageScaling = .scaleProportionallyDown
        }
        b.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    }

    @objc private func tabSendClicked() { switchTab(0) }
    @objc private func tabReceiveClicked() { switchTab(1) }

    private func switchTab(_ idx: Int) {
        // remove existing
        for v in contentHost.subviews { v.removeFromSuperview() }
        let view = (idx == 0) ? sendView : receiveView
        view.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            view.topAnchor.constraint(equalTo: contentHost.topAnchor),
            view.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
        ])
        styleTab(tabSend, active: idx == 0)
        styleTab(tabReceive, active: idx == 1)
        if idx == 1 { receiveView.onShow() } else { receiveView.onHide() }
    }

    private func styleTab(_ b: NSButton, active: Bool) {
        b.layer?.backgroundColor = (active ? BeamTheme.accent : BeamTheme.card).cgColor
        b.contentTintColor = active ? .white : BeamTheme.inkSoft
        b.attributedTitle = NSAttributedString(string: b.title, attributes: [
            .foregroundColor: active ? NSColor.white : BeamTheme.inkSoft,
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold)
        ])
    }
}

// MARK: - Gradient view

final class GradientView: NSView {
    private let grad = CAGradientLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        grad.colors = [BeamTheme.bgTop.cgColor, BeamTheme.bgBottom.cgColor]
        grad.startPoint = CGPoint(x: 0.5, y: 1); grad.endPoint = CGPoint(x: 0.5, y: 0)
        layer?.addSublayer(grad)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); grad.frame = bounds }
}

// MARK: - Helpers

func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
              color: NSColor = BeamTheme.ink, serif: Bool = false, mono: Bool = false) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = serif ? BeamTheme.serif(size, weight) : (mono ? BeamTheme.mono(size, weight) : NSFont.systemFont(ofSize: size, weight: weight))
    l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    l.isSelectable = false
    return l
}

// MARK: - Send panel

final class SendPanel: NSView {
    private let qrView = NSImageView()
    private let statusLabel = makeLabel("Choose a file to beam", size: 18, weight: .medium, serif: true)
    private let subLabel = makeLabel("It will be encoded into a stream of QR codes.", size: 12, color: BeamTheme.inkSoft)
    private let frameLabel = makeLabel("", size: 11, color: BeamTheme.inkFaint, mono: true)
    private let infoStack = NSStackView()
    private let chooseBtn = NSButton(title: "Choose File…", target: nil, action: nil)
    private let stopBtn = NSButton(title: "Stop", target: nil, action: nil)

    private var chunked: ChunkedFile?
    private var frameIndex = 0
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        // Drop card
        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = BeamTheme.card.withAlphaComponent(0.6).cgColor
        card.layer?.cornerRadius = 18
        card.layer?.borderColor = BeamTheme.line.cgColor
        card.layer?.borderWidth = 1.2
        card.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: nil)
        icon.contentTintColor = BeamTheme.accent
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        icon.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [icon, statusLabel, subLabel, chooseBtn])
        stack.orientation = .vertical; stack.alignment = .centerX; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])

        chooseBtn.target = self; chooseBtn.action = #selector(chooseFile)
        chooseBtn.bezelStyle = .rounded
        chooseBtn.contentTintColor = BeamTheme.accent

        // QR container
        qrView.imageScaling = .scaleProportionallyUpOrDown
        qrView.wantsLayer = true
        qrView.layer?.backgroundColor = NSColor.white.cgColor
        qrView.layer?.cornerRadius = 12
        qrView.translatesAutoresizingMaskIntoConstraints = false
        qrView.widthAnchor.constraint(equalToConstant: 300).isActive = true
        qrView.heightAnchor.constraint(equalToConstant: 300).isActive = true

        let rightStack = NSStackView()
        rightStack.orientation = .vertical; rightStack.alignment = .leading; rightStack.spacing = 10
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSStackView(views: [card, qrView])
        // We'll toggle visibility; build both layouts in a stack
        let main = NSStackView()
        main.orientation = .horizontal; main.alignment = .top; main.spacing = 24
        main.translatesAutoresizingMaskIntoConstraints = false

        // Initial: show picker card, hide qr
        card.widthAnchor.constraint(equalToConstant: 360).isActive = true
        card.heightAnchor.constraint(equalToConstant: 260).isActive = true

        let infoCard = NSView()
        infoCard.wantsLayer = true
        infoCard.layer?.backgroundColor = BeamTheme.card.cgColor
        infoCard.layer?.cornerRadius = 14
        infoCard.layer?.borderColor = BeamTheme.line.cgColor
        infoCard.layer?.borderWidth = 1
        infoCard.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = makeLabel("", size: 16, weight: .semibold, serif: true)
        nameLabel.tag = 100
        let rows = NSStackView()
        rows.orientation = .vertical; rows.alignment = .leading; rows.spacing = 6
        rows.translatesAutoresizingMaskIntoConstraints = false
        infoCard.addSubview(nameLabel)
        infoCard.addSubview(rows)
        infoCard.addSubview(stopBtn)
        infoCard.addSubview(frameLabel)
        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: infoCard.leadingAnchor, constant: 14),
            nameLabel.topAnchor.constraint(equalTo: infoCard.topAnchor, constant: 14),
            rows.leadingAnchor.constraint(equalTo: infoCard.leadingAnchor, constant: 14),
            rows.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 8),
            rows.trailingAnchor.constraint(equalTo: infoCard.trailingAnchor, constant: -14),
            frameLabel.leadingAnchor.constraint(equalTo: infoCard.leadingAnchor, constant: 14),
            frameLabel.bottomAnchor.constraint(equalTo: infoCard.bottomAnchor, constant: -12),
            stopBtn.trailingAnchor.constraint(equalTo: infoCard.trailingAnchor, constant: -14),
            stopBtn.bottomAnchor.constraint(equalTo: infoCard.bottomAnchor, constant: -10),
        ])
        infoCard.widthAnchor.constraint(equalToConstant: 260).isActive = true
        infoCard.heightAnchor.constraint(equalToConstant: 300).isActive = true

        stopBtn.target = self; stopBtn.action = #selector(stopSending)
        stopBtn.bezelStyle = .rounded

        // Layout: left = card (picker) or qr, right = info
        let leftContainer = NSView()
        leftContainer.translatesAutoresizingMaskIntoConstraints = false
        leftContainer.addSubview(card)
        leftContainer.addSubview(qrView)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leftContainer.leadingAnchor),
            card.topAnchor.constraint(equalTo: leftContainer.topAnchor),
            qrView.leadingAnchor.constraint(equalTo: leftContainer.leadingAnchor),
            qrView.topAnchor.constraint(equalTo: leftContainer.topAnchor),
        ])
        // store refs
        self.pickerCard = card
        self.qrViewRef = qrView
        self.leftContainer = leftContainer
        self.infoCard = infoCard
        self.nameLabelRef = nameLabel
        self.rowsRef = rows

        main.setViews([leftContainer, infoCard], in: .leading)
        addSubview(main)
        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            main.topAnchor.constraint(equalTo: topAnchor),
            main.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])

        showPicker()
    }

    private var pickerCard: NSView!
    private var qrViewRef: NSImageView!
    private var leftContainer: NSView!
    private var infoCard: NSView!
    private var nameLabelRef: NSTextField!
    private var rowsRef: NSStackView!

    private func showPicker() {
        pickerCard.isHidden = false
        qrViewRef.isHidden = true
        infoCard.isHidden = true
        statusLabel.stringValue = "Choose a file to beam"
        subLabel.stringValue = "It will be encoded into a stream of QR codes."
    }

    @objc private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let c = try FileChunker.chunk(url: url)
                chunked = c
                startSending(c)
            } catch {
                statusLabel.stringValue = "Failed: \(error.localizedDescription)"
            }
        }
    }

    private func startSending(_ c: ChunkedFile) {
        pickerCard.isHidden = true
        qrViewRef.isHidden = false
        infoCard.isHidden = false
        nameLabelRef.stringValue = c.name
        // info rows
        for v in rowsRef.arrangedSubviews { rowsRef.removeArrangedSubview(v); v.removeFromSuperview() }
        addInfoRow("Size", Fmt.bytes(c.meta.size))
        addInfoRow("Chunks", "\(c.meta.chunks)")
        addInfoRow("Frame rate", "10 fps")
        frameIndex = 0
        renderFrame()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, let c = self.chunked else { return }
            self.frameIndex = (self.frameIndex + 1) % c.frames.count
            self.renderFrame()
        }
    }

    private func addInfoRow(_ k: String, _ v: String) {
        let key = makeLabel(k, size: 11, weight: .semibold, color: BeamTheme.inkFaint)
        let val = makeLabel(v, size: 11, color: BeamTheme.inkSoft, mono: true)
        let row = NSStackView(views: [key, val])
        row.orientation = .horizontal; row.spacing = 8
        row.distribution = .fill
        key.setContentHuggingPriority(.required, for: .horizontal)
        rowsRef.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rowsRef.widthAnchor).isActive = true
    }

    private func renderFrame() {
        guard let c = chunked else { return }
        let text = c.frames[frameIndex]
        if let img = QRGen.image(for: text) {
            qrViewRef.image = img
        }
        frameLabel.stringValue = "Frame \(frameIndex + 1) of \(c.frames.count)"
    }

    @objc private func stopSending() {
        timer?.invalidate(); timer = nil
        chunked = nil
        frameIndex = 0
        showPicker()
    }
}

// MARK: - Receive panel

final class ReceivePanel: NSView {
    private let assembler = FrameAssembler()
    private let scanner = MacQRScanner()
    private var cameraView: NSView!
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var running = false

    // UI
    private let nameLabel = makeLabel("", size: 12, color: BeamTheme.inkSoft)
    private let sizeLabel = makeLabel("", size: 11, color: BeamTheme.inkSoft, mono: true)
    private let chunksLabel = makeLabel("", size: 11, color: BeamTheme.inkSoft, mono: true)
    private let progress = NSProgressIndicator()
    private let progressLabel = makeLabel("0 / 0 chunks", size: 11, color: BeamTheme.inkFaint, mono: true)
    private let statusLabel = makeLabel("Waiting for sender's code…", size: 12, color: BeamTheme.inkSoft)
    private let savedLabel = makeLabel("", size: 12, weight: .semibold, color: BeamTheme.good)
    private let startBtn = NSButton(title: "Start Camera", target: nil, action: nil)
    private let resetBtn = NSButton(title: "Reset", target: nil, action: nil)
    private let revealBtn = NSButton(title: "Reveal in Finder", target: nil, action: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        build()
        // observe assembler via timer polling (simple)
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.refresh() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func onShow() { }
    func onHide() { if running { stop() } }

    private func build() {
        cameraView = NSView()
        cameraView.wantsLayer = true
        cameraView.layer?.backgroundColor = NSColor.black.cgColor
        cameraView.layer?.cornerRadius = 12
        cameraView.translatesAutoresizingMaskIntoConstraints = false
        cameraView.widthAnchor.constraint(equalToConstant: 320).isActive = true
        cameraView.heightAnchor.constraint(equalToConstant: 320).isActive = true

        let rightStack = NSStackView()
        rightStack.orientation = .vertical; rightStack.alignment = .leading; rightStack.spacing = 10
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        // Title
        let title = makeLabel("Receiving", size: 18, weight: .semibold, serif: true)
        rightStack.addArrangedSubview(title)

        // meta rows
        let metaStack = NSStackView()
        metaStack.orientation = .vertical; metaStack.alignment = .leading; metaStack.spacing = 4
        metaStack.addArrangedSubview(makeRow("File", nameLabel))
        metaStack.addArrangedSubview(makeRow("Size", sizeLabel))
        metaStack.addArrangedSubview(makeRow("Chunks", chunksLabel))
        rightStack.addArrangedSubview(metaStack)

        statusLabel.maximumNumberOfLines = 2
        rightStack.addArrangedSubview(statusLabel)

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0; progress.maxValue = 1
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.widthAnchor.constraint(equalToConstant: 240).isActive = true
        rightStack.addArrangedSubview(progress)
        rightStack.addArrangedSubview(progressLabel)

        savedLabel.isHidden = true
        rightStack.addArrangedSubview(savedLabel)
        revealBtn.isHidden = true
        revealBtn.bezelStyle = .rounded
        revealBtn.target = self; revealBtn.action = #selector(reveal)
        rightStack.addArrangedSubview(revealBtn)

        startBtn.bezelStyle = .rounded
        startBtn.target = self; startBtn.action = #selector(toggle)
        resetBtn.bezelStyle = .rounded
        resetBtn.target = self; resetBtn.action = #selector(reset)
        let btns = NSStackView(views: [startBtn, resetBtn])
        btns.orientation = .horizontal; btns.spacing = 8
        rightStack.addArrangedSubview(btns)

        let main = NSStackView(views: [cameraView, rightStack])
        main.orientation = .horizontal; main.alignment = .top; main.spacing = 24
        main.translatesAutoresizingMaskIntoConstraints = false
        addSubview(main)
        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            main.topAnchor.constraint(equalTo: topAnchor),
        ])
    }

    private func makeRow(_ key: String, _ value: NSTextField) -> NSView {
        let k = makeLabel(key, size: 11, weight: .semibold, color: BeamTheme.inkFaint)
        let row = NSStackView(views: [k, value])
        row.orientation = .horizontal; row.spacing = 8
        k.widthAnchor.constraint(equalToConstant: 60).isActive = true
        return row
    }

    @objc private func toggle() {
        if running { stop() } else { start() }
    }

    private func start() {
        assembler.reset()
        scanner.onCode = { [weak self] code in
            self?.assembler.ingest(code)
        }
        // setup preview layer
        if previewLayer == nil {
            let pl = AVCaptureVideoPreviewLayer(session: scanner.session)
            pl.videoGravity = .resizeAspectFill
            cameraView.layer?.addSublayer(pl)
            pl.frame = cameraView.bounds
            previewLayer = pl
        }
        scanner.start()
        running = true
        startBtn.title = "Stop"
    }

    private func stop() {
        scanner.stop()
        running = false
        startBtn.title = "Start Camera"
    }

    @objc private func reset() {
        assembler.reset()
        refresh()
    }

    @objc private func reveal() {
        if let url = assembler.savedURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    private func refresh() {
        if let m = assembler.meta {
            nameLabel.stringValue = m.name
            sizeLabel.stringValue = Fmt.bytes(m.size)
            chunksLabel.stringValue = "\(m.chunks)"
        } else {
            nameLabel.stringValue = "—"
            sizeLabel.stringValue = "—"
            chunksLabel.stringValue = "—"
        }
        let total = max(assembler.total, 1)
        progress.maxValue = Double(total)
        progress.doubleValue = Double(assembler.received.count)
        progressLabel.stringValue = "\(assembler.received.count) / \(assembler.total) chunks"
        if assembler.done {
            statusLabel.stringValue = "Complete"
            savedLabel.stringValue = "Saved: \(assembler.savedURL?.lastPathComponent ?? "")"
            savedLabel.isHidden = false
            revealBtn.isHidden = false
        } else if let e = assembler.error {
            statusLabel.stringValue = e
        } else if assembler.meta != nil {
            statusLabel.stringValue = "Receiving…"
        } else {
            statusLabel.stringValue = "Waiting for sender's code…"
        }
        // update preview layer frame
        previewLayer?.frame = cameraView.bounds
    }
}

// MARK: - Main

@main
struct BeamMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppController()
        app.delegate = delegate
        app.run()
    }
}