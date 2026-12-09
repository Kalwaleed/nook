import AppKit
import NookKit

/// A nonactivating panel can receive typing without bringing Nook in front of Mission Control.
final class ActiveSpaceHeading: NSPanel {
    private let button = NSButton()
    private let renameController: RenameController
    private var uuid: String?
    private var savedName = ""

    init(renameController: RenameController) {
        self.renameController = renameController
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none

        let glass = NSVisualEffectView()
        glass.material = .hudWindow
        glass.state = .active
        glass.blendingMode = .behindWindow
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 16
        glass.layer?.masksToBounds = true
        contentView = glass

        button.isBordered = false
        button.font = .systemFont(ofSize: 104, weight: .semibold)
        button.title = ""
        button.lineBreakMode = .byTruncatingTail
        button.target = self
        button.action = #selector(beginRename)
        button.setAccessibilityHelp("Rename this desktop")
        glass.addSubview(button)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func show(uuid: String, title: String, savedName: String?, on screen: NSScreen) {
        if self.uuid != uuid {
            renameController.dismissEditor(in: self)
        }
        self.uuid = uuid
        self.savedName = savedName ?? ""
        button.title = title
        let width = min(screen.frame.width * 0.8, max(120, button.fittingSize.width + 44))
        let height = button.fittingSize.height + 24
        let rect = NSRect(x: screen.frame.midX - width / 2, y: screen.frame.midY - height / 2,
                          width: width, height: height).integral
        setFrame(rect, display: true)
        button.frame = NSRect(origin: .zero, size: rect.size)
        if !isVisible { orderFrontRegardless() }
    }

    @objc private func beginRename() {
        guard let uuid else { return }
        makeKey()
        renameController.present(for: uuid, over: button.frame.insetBy(dx: 10, dy: 13),
                                 in: self, initialName: savedName)
    }

    override func close() {
        renameController.dismissEditor(in: self)
        super.close()
    }
}
