import AppKit
import NookKit
import XCTest

final class ActiveSpaceHeadingTests: XCTestCase {
    func testCompactLabelCoversNativeRowOnOffsetDisplay() {
        let origin = CGPoint(x: 2560, y: 67)
        let thumbnail = SpaceThumbnail(axTitle: "Desktop 5",
            frame: CGRect(x: 3706.5, y: 35, width: 68, height: 24), labelFrame: nil)
        let strip = CGRect(x: 0, y: 0, width: 2560, height: 40)
        let local = thumbnail.relative(to: origin).alignedInCompactStrip(strip)
        XCTAssertEqual(local.labelFrame, CGRect(x: 1146.5, y: 8, width: 68, height: 24))
    }

    @MainActor
    func testChangingMenuBarOwnerSelectsThatDisplaysActiveDesktop() {
        let spaces = [
            SpaceInfo(uuid: "a", displayID: 0, isActive: true, displayIdentifier: "left"),
            SpaceInfo(uuid: "b", displayID: 1, isActive: false, displayIdentifier: "right"),
            SpaceInfo(uuid: "c", displayID: 1, isActive: true, displayIdentifier: "right")
        ]
        let names = ["a": "Coding", "b": "Music", "c": "Music"]
        XCTAssertEqual(StatusBarController.title(for: "left", spaces: spaces, names: names), "Coding")
        XCTAssertEqual(StatusBarController.title(for: "right", spaces: spaces, names: names), "Music 2")
        XCTAssertNil(StatusBarController.title(for: "missing", spaces: spaces, names: names))
        XCTAssertEqual(StatusBarController.title(for: "right", spaces: [spaces[0]], names: names), "Coding")
    }

    func testSecondaryMonitorThumbnailAndLabelUseDisplayLocalCoordinates() {
        let thumbnail = SpaceThumbnail(axTitle: "Desktop 2",
            frame: CGRect(x: 2900, y: 55, width: 120, height: 24),
            labelFrame: CGRect(x: 2910, y: 100, width: 100, height: 18))
        let local = thumbnail.relative(to: CGPoint(x: 2560, y: 67))
        XCTAssertEqual(local.frame, CGRect(x: 340, y: -12, width: 120, height: 24))
        XCTAssertEqual(local.labelFrame, CGRect(x: 350, y: 33, width: 100, height: 18))
    }

    @MainActor
    func testOverlayCoversSecondaryScreen() async throws {
        guard let screen = NSScreen.screens.dropFirst().first else {
            throw XCTSkip("Requires a secondary display")
        }
        let session = try await Session(names: ["a": "Planning"], screen: screen)
        defer { session.finish() }
        session.show(active: "a", compact: true)
        try await session.waitForTitle("Planning", display: 1)
        let overlays = NSApp.windows.filter {
            $0.contentView.map { String(describing: type(of: $0)) == "MCOverlayContentView" } == true
        }
        XCTAssertFalse(overlays.isEmpty)
        for window in overlays {
            XCTAssertEqual(window.frame, screen.frame)
            let content = try XCTUnwrap(window.contentView)
            content.layoutSubtreeIfNeeded()
            let box = try XCTUnwrap(content.subviews.first)
            let text = try XCTUnwrap(box.subviews.compactMap { $0 as? NSTextField }.first)
            XCTAssertEqual(text.font?.pointSize, 18)
            XCTAssertEqual(text.alignment, .center)
            XCTAssertEqual(text.frame.midX, box.bounds.midX, accuracy: 0.5)
            XCTAssertEqual(text.frame.midY, box.bounds.midY, accuracy: 0.5)
            if text.stringValue == "Planning" {
                XCTAssertGreaterThanOrEqual(text.bounds.width, text.intrinsicContentSize.width)
                let next = try XCTUnwrap(content.subviews.dropFirst().first)
                XCTAssertLessThan(box.frame.maxX, next.frame.minX)
            }
        }
    }

    @MainActor
    func testSwipeWithUnchangedThumbnailsUpdatesOnlyTheAffectedHeading() async throws {
        let session = try await Session(names: ["a": "Coding", "b": "Email", "c": "Music"])
        defer { session.finish() }
        session.show(active: "a")
        try await session.waitForTitle("Coding", display: 1)
        try await session.waitForTitle("Music", display: 2)
        let first = try XCTUnwrap(session.controller.headings[1])
        let second = try XCTUnwrap(session.controller.headings[2])

        session.show(active: "b")
        try await session.waitForTitle("Email", display: 1)
        XCTAssertTrue(first === session.controller.headings[1])
        XCTAssertTrue(second === session.controller.headings[2])
        XCTAssertEqual(session.button(on: 2)?.title, "Music")
    }

    @MainActor
    func testRenameFromHeadingSavesOnReturnAndDiscardsUnfinishedEdits() async throws {
        let session = try await Session(names: ["a": "Coding", "b": "Coding"])
        defer { session.finish() }
        session.show(active: "b")
        try await session.waitForTitle("Coding 2", display: 1)

        func typeDraft() throws -> NSTextView {
            let button = try XCTUnwrap(session.button(on: 1))
            button.performClick(nil)
            let field = try XCTUnwrap(session.field)
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            XCTAssertEqual(editor.string, "Coding")
            editor.selectAll(nil)
            editor.insertText("Inbox", replacementRange: editor.selectedRange())
            return editor
        }

        try typeDraft().doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(session.field)
        _ = try typeDraft()
        session.show(active: "a")
        try await session.waitForTitle("Coding 1", display: 1)
        XCTAssertNil(session.field)
        session.show(active: "b")
        try await session.waitForTitle("Coding 2", display: 1)

        _ = try typeDraft()
        let panel = try XCTUnwrap(session.controller.headings[1])
        session.detector.publishIfChanged(nil)
        try await session.waitUntil { session.controller.headings.isEmpty }
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.contentView?.subviews.first { $0 is NSTextField })
        let beforeSave = await session.store.allMappings()
        XCTAssertEqual(beforeSave, ["a": "Coding", "b": "Coding"])

        session.show(active: "b")
        try await session.waitForTitle("Coding 2", display: 1)
        try typeDraft().doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await session.waitForTitle("Inbox", display: 1)
        XCTAssertNil(session.field)
        let afterSave = await session.store.allMappings()
        XCTAssertEqual(afterSave, ["a": "Coding", "b": "Inbox"])
    }
}

/// Feed synthetic Mission Control snapshots through the detector and window controllers.
/// Two logical displays share one test screen so CI needs neither extra monitors nor AX access.
@MainActor
private final class Session {
    let detector = MissionControlDetector(tracker: CGSSpaceTracker())
    let controller: MissionControlLabelController
    let store: SpaceStore
    private let suite = "Nook.HeadingTests." + UUID().uuidString
    private let defaults: UserDefaults

    init(names: [String: String], screen target: NSScreen? = nil) async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(target ?? NSScreen.screens.first)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        store = SpaceStore(defaults: defaults)
        for (uuid, name) in names { await store.setName(name, for: uuid) }
        controller = MissionControlLabelController(store: store, detector: detector,
            renameController: RenameController(store: store), resolveScreen: { _, _ in screen })
    }

    func show(active: String, compact: Bool = false) {
        func display(_ id: UInt32, spaces: [String], active: String) -> MCSnapshot.DisplayEntry {
            let thumbnails = spaces.indices.map { index in
                SpaceThumbnail(axTitle: "Desktop \(index + 1)",
                    frame: CGRect(x: index * 100 + 100, y: 20, width: 90, height: 60),
                    labelFrame: compact ? CGRect(x: index * 100 + 115, y: 8, width: 60, height: 24) : nil)
            }
            return .init(displayID: id, spaces: spaces.map { SpaceInfo(uuid: $0, displayID: id, isActive: $0 == active) },
                         thumbnails: thumbnails, stage: compact ? .strip : .expanded, synthesized: false)
        }
        detector.publishIfChanged(MCSnapshot(displays: [
            display(1, spaces: ["a", "b"], active: active), display(2, spaces: ["c"], active: "c")
        ]))
    }

    func button(on display: UInt32) -> NSButton? {
        controller.headings[display]?.contentView?.subviews.compactMap { $0 as? NSButton }.first
    }

    var field: NSTextField? {
        controller.headings[1]?.contentView?.subviews.compactMap { $0 as? NSTextField }.first
    }

    func waitForTitle(_ title: String, display: UInt32) async throws {
        try await waitUntil { self.button(on: display)?.title == title }
        XCTAssertEqual(button(on: display)?.title, title)
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }

    func finish() {
        detector.publishIfChanged(nil)
        defaults.removePersistentDomain(forName: suite)
    }
}
