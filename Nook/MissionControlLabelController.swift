import ApplicationServices
import AppKit
import Combine
import NookKit

final class MissionControlLabelController {
    private let detector: MissionControlDetector
    private let store: SpaceStore
    private(set) var headings: [UInt32: ActiveSpaceHeading] = [:]
    private let resolveScreen: (UInt32, Int) -> NSScreen?
    private let renameController: RenameController

    // One overlay window per CGDirectDisplayID
    private var overlays: [UInt32: MCOverlayWindowController] = [:]
    private var cancellables: Set<AnyCancellable> = []
    // Cached on each MC open so per-snapshot updates stay synchronous (10 Hz).
    private var mappings: [String: String] = [:]

    convenience init(store: SpaceStore, tracker: any SpaceTrackerProtocol, renameController: RenameController) {
        let detector = MissionControlDetector(tracker: tracker)
        self.init(store: store, detector: detector, renameController: renameController)
        detector.startPolling()
    }

    init(store: SpaceStore, detector: MissionControlDetector, renameController: RenameController,
         resolveScreen: @escaping (UInt32, Int) -> NSScreen? = screen(forDisplayID:fallbackIndex:)) {
        self.store = store
        self.renameController = renameController
        self.detector = detector
        self.resolveScreen = resolveScreen
        renameController.didCommit = { [weak self] in self?.refreshMappings() }

        refreshMappings()  // warm cache so labels show custom names on first frame

        detector.snapshots
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                guard let self else { return }
                if let snapshot {
                    if self.overlays.isEmpty { self.refreshMappings() }
                    self.apply(snapshot: snapshot)
                } else {
                    self.hideLabels()
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Snapshot handling

    private func refreshMappings() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.mappings = await self.store.allMappings()
            // Redraw with fresh names if MC is open and stuck on a deduped snapshot.
            if let current = self.detector.currentSnapshot, !self.overlays.isEmpty {
                self.apply(snapshot: current)
            }
        }
    }

    private func apply(snapshot: MCSnapshot) {
        let displays = Set(snapshot.displays.map(\.displayID))
        for id in overlays.keys.filter({ !displays.contains($0) }) {
            overlays.removeValue(forKey: id)?.close()
            headings.removeValue(forKey: id)?.close()
        }
        for (idx, entry) in snapshot.displays.enumerated() {
            guard let scr = resolveScreen(entry.displayID, idx) else { continue }
            let specs = labelSpecs(for: entry)

            if let existing = overlays[entry.displayID] {
                existing.update(labels: specs, screen: scr, stage: entry.stage)
            } else {
                let wc = MCOverlayWindowController(screen: scr, labels: specs, stage: entry.stage) { [weak self] uuid, rect, window in
                    self?.renameController.present(for: uuid, over: rect, in: window)
                }
                overlays[entry.displayID] = wc
                wc.showWindow(nil)
            }
            if let index = entry.spaces.firstIndex(where: \.isActive) {
                let uuid = entry.spaces[index].uuid
                var title = indexedDisplayName(for: uuid, in: entry.spaces.map { ($0.uuid, mappings[$0.uuid]) })
                if mappings[uuid] == nil, entry.thumbnails.indices.contains(index) {
                    title = entry.thumbnails[index].axTitle
                }
                let heading = headings[entry.displayID] ?? ActiveSpaceHeading(renameController: renameController)
                headings[entry.displayID] = heading
                heading.show(uuid: uuid, title: title, savedName: mappings[uuid], on: scr)
            } else {
                headings.removeValue(forKey: entry.displayID)?.close()
            }
        }
    }

    private func labelSpecs(for entry: MCSnapshot.DisplayEntry) -> [LabelSpec] {
        let displaySpaces = entry.spaces
        return entry.thumbnails.enumerated().map { i, thumb in
            let uuid = i < displaySpaces.count ? displaySpaces[i].uuid : nil
            let text = uuid.flatMap { mappings[$0] } ?? thumb.axTitle
            return LabelSpec(uuid: uuid, text: text, axFrame: thumb.frame, axLabelFrame: thumb.labelFrame)
        }
    }

    private func hideLabels() {
        headings.values.forEach { $0.close() }
        headings.removeAll()
        overlays.values.forEach { $0.close() }
        overlays.removeAll()
        mappings = [:]
    }
}

// MARK: - LabelSpec

fileprivate struct LabelSpec {
    let uuid: String?
    let text: String
    let axFrame: CGRect  // Quartz/AX coords: y=0 at top of display, increases down
    let axLabelFrame: CGRect?  // exact frame of macOS's native text label, when AX exposes it
}

// MARK: - MCOverlayWindowController

// One borderless, transparent, full-screen window per display.
// Labels appear over each Space thumbnail; the rest of the window is click-through.
// Reused across snapshots: `update(labels:screen:)` repositions/retitles existing views
// rather than tearing down NSVisualEffectView instances 10× a second.
fileprivate final class MCOverlayWindowController: NSWindowController {
    typealias RenameCallback = (_ uuid: String, _ labelRect: NSRect, _ window: NSWindow) -> Void

    private let contentLayer: MCOverlayContentView
    private var labelViews: [SpaceLabelView] = []
    private let onRename: RenameCallback

    init(screen: NSScreen, labels: [LabelSpec], stage: MCSnapshot.Stage, onRename: @escaping RenameCallback) {
        let win = NSWindow(
            contentRect: CGRect(origin: .zero, size: screen.frame.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        win.level            = .screenSaver
        win.isOpaque         = false
        win.backgroundColor  = .clear
        win.ignoresMouseEvents = false  // custom hitTest in content view gates this
        win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        self.contentLayer = MCOverlayContentView(frame: CGRect(origin: .zero, size: screen.frame.size))
        win.contentView = contentLayer
        self.onRename = onRename
        super.init(window: win)

        update(labels: labels, screen: screen, stage: stage)
    }

    required init?(coder: NSCoder) { nil }

    func update(labels: [LabelSpec], screen: NSScreen, stage: MCSnapshot.Stage) {
        if window?.frame != screen.frame { window?.setFrame(screen.frame, display: false) }
        contentLayer.hitTestRects.removeAll(keepingCapacity: true)

        // Reuse views when count matches (the common case for stage 1 ↔ stage 2 transitions).
        if labelViews.count != labels.count {
            labelViews.forEach { $0.removeFromSuperview() }
            labelViews = labels.map { _ in
                let v = SpaceLabelView()
                contentLayer.addSubview(v)
                return v
            }
        }

        let centers = labels.map { ($0.axLabelFrame ?? $0.axFrame).midX }
        for (i, spec) in labels.enumerated() {
            let view = labelViews[i]
            let frame: NSRect
            if let labelAX = spec.axLabelFrame {
                // Overlay sits exactly where macOS draws its native label. Pad a couple of
                // points to fully cover the rendered text and its descender/baseline.
                let r = axToWindow(labelAX, screenHeight: screen.frame.height)
                frame = r.insetBy(dx: -4, dy: -2)
            } else {
                let localRect = axToWindow(spec.axFrame, screenHeight: screen.frame.height)
                frame = labelRect(for: localRect, stage: stage, screen: screen)
            }
            // Each name can grow up to the midpoint between adjacent desktops.
            var available = 2 * min(frame.midX, screen.frame.width - frame.midX)
            for neighbor in [i - 1, i + 1] where centers.indices.contains(neighbor) {
                available = min(available, abs(centers[neighbor] - frame.midX) - 2)
            }
            let preferred = max(frame.width, SpaceLabelView.preferredWidth(for: spec.text))
            let width = max(0, min(preferred, available))
            view.frame = frame.insetBy(dx: (frame.width - width) / 2, dy: 0)
            view.setText(spec.text)
            view.onContextClick = { [weak self, weak view] in
                guard let self, let view, let uuid = spec.uuid, let win = self.window else { return }
                self.onRename(uuid, view.frame, win)
            }
            contentLayer.hitTestRects.append(view.frame)
        }
    }
}

// Converts an AX display-local Quartz rect (y=0 top) to an AppKit window-local rect (y=0 bottom).
private func axToWindow(_ axRect: CGRect, screenHeight: CGFloat) -> CGRect {
    CGRect(x: axRect.minX, y: screenHeight - axRect.maxY, width: axRect.width, height: axRect.height)
}

// In stage 2 (expanded thumbnails) the AX button frame is in display-local screen
// coords and we can position the label flush under it. In stage 1 (the trackpad-swipe
// strip) AX reports button frames in a coord space that's offset above the visible
// display. When the Dock omits the bar geometry, center the label in a 40-point strip.
private func labelRect(for thumbnailWindow: CGRect, stage: MCSnapshot.Stage, screen: NSScreen) -> CGRect {
    let h: CGFloat = 22
    if stage == .strip {
        let w: CGFloat = max(thumbnailWindow.width, 60)
        let x = thumbnailWindow.midX - w / 2
        let y = screen.frame.height - 20 - h / 2
        return CGRect(x: x, y: y, width: w, height: h)
    }
    let w: CGFloat = thumbnailWindow.width
    let x = thumbnailWindow.midX - w / 2
    let y = thumbnailWindow.minY - h - 6
    return CGRect(x: x, y: y, width: w, height: h)
}

// MARK: - MCOverlayContentView

// Transparent full-screen view. Only regions listed in hitTestRects receive mouse events;
// all other areas pass clicks through to Mission Control beneath.
fileprivate final class MCOverlayContentView: NSView {
    var hitTestRects: [CGRect] = []

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard hitTestRects.contains(where: { $0.contains(point) }) else { return nil }
        return super.hitTest(point)
    }

    override var mouseDownCanMoveWindow: Bool { false }
}

// MARK: - SpaceLabelView

fileprivate final class SpaceLabelView: NSView {
    private static let labelFont = NSFont.systemFont(ofSize: 18, weight: .medium)

    static func preferredWidth(for name: String) -> CGFloat {
        let prefix = name.prefix(8)
        let sample = String(prefix) + String(repeating: "0", count: 8 - prefix.count)
        let width = (sample as NSString).size(withAttributes: [.font: labelFont]).width
        return ceil(width) + 8
    }
    var onContextClick: (() -> Void)?
    private let textField = NSTextField(labelWithString: "")
    private let backdrop = NSVisualEffectView()

    init() {
        super.init(frame: .zero)

        // Blurred backdrop hides the native macOS "Desktop N" label underneath
        // (which is part of the Mission Control window, behind our overlay).
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 6
        backdrop.layer?.masksToBounds = true
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)

        textField.font          = Self.labelFont
        textField.textColor     = .white
        textField.drawsBackground = false
        textField.isBezeled     = false
        textField.isEditable    = false
        textField.isSelectable  = false
        textField.alignment     = .center
        textField.lineBreakMode = .byTruncatingTail
        textField.maximumNumberOfLines = 1
        textField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textField)
        NSLayoutConstraint.activate([
            textField.leadingAnchor.constraint(equalTo: leadingAnchor),
            textField.trailingAnchor.constraint(equalTo: trailingAnchor),
            textField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var frame: NSRect {
        didSet {
            backdrop.frame = bounds
        }
    }

    func setText(_ s: String) { textField.stringValue = s }

    override func rightMouseDown(with event: NSEvent) { onContextClick?() }

    override func mouseDown(with event: NSEvent) {
        // Ctrl-click is the macOS-standard equivalent of a right-click.
        if event.modifierFlags.contains(.control) { onContextClick?() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
