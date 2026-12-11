import AppKit
import Combine
import NookKit

@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> UInt32

@_silgen_name("CGSCopyActiveMenuBarDisplayIdentifier")
private func CGSCopyActiveMenuBarDisplayIdentifier(_ connection: UInt32) -> CFString?

@MainActor
final class StatusBarController {
    private let statusItem: NSStatusItem
    private let store: SpaceStore
    private let tracker: any SpaceTrackerProtocol
    private let onShowSettings: () -> Void
    private var cancellables: Set<AnyCancellable> = []
    private var refreshTask: Task<Void, Never>?

    private var nameItem: NSMenuItem!

    init(store: SpaceStore, tracker: any SpaceTrackerProtocol, onShowSettings: @escaping () -> Void) {
        self.store = store
        self.tracker = tracker
        self.onShowSettings = onShowSettings

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "Nook"

        buildMenu()

        // Moving focus between monitors need not change either monitor's Space.
        let activeDisplay = Timer.publish(every: 0.5, tolerance: 0.1, on: .main, in: .common)
            .autoconnect()
            .prepend(Date())
            .map { _ in CGSCopyActiveMenuBarDisplayIdentifier(CGSMainConnectionID()) as String? }
            .removeDuplicates()
        let displayChanges = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .map { _ in () }
        tracker.spaceChanges.map { _ in () }.merge(with: displayChanges).prepend(())
            .combineLatest(activeDisplay)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, identifier in
                guard let self else { return }
                self.refreshTask?.cancel()
                self.refreshTask = Task { await self.refresh(identifier: identifier) }
            }
            .store(in: &cancellables)
    }

    private func buildMenu() {
        let menu = NSMenu()

        nameItem = NSMenuItem(title: "—", action: nil, keyEquivalent: "")
        nameItem.isEnabled = false
        menu.addItem(nameItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "Quit Nook", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func refresh(identifier: String?) async {
        let spaces = tracker.allSpaces()
        let names = await store.allMappings()
        guard !Task.isCancelled else { return }
        let name = Self.title(for: identifier, spaces: spaces, names: names)
        statusItem.button?.title = name ?? "Nook"
        nameItem.title = name ?? "—"
    }

    static func title(for identifier: String?, spaces: [SpaceInfo], names: [String: String]) -> String? {
        // With shared Spaces, WindowServer can expose a single list for all screens.
        let singleDisplay = Set(spaces.map(\.displayID)).count == 1
        let matching = singleDisplay ? spaces : spaces.filter {
            identifier != nil && $0.displayIdentifier == identifier
        }
        guard let active = matching.first(where: \.isActive) else { return nil }
        return indexedDisplayName(for: active.uuid, in: matching.map { ($0.uuid, names[$0.uuid]) })
    }

    @objc private func openSettings() {
        onShowSettings()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
