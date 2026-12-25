import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let state = PanelState()
    private let popover = NSPopover()
    private var item: NSStatusItem!
    private var observer: UsageObserver?
    private var folder: URL?
    private let bookmark = "sessionDirectory"
    private var generation = 0
    private var escapeMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = Robot.image()
            button.target = self
            button.action = #selector(toggle)
            button.setAccessibilityLabel("Codex Usage")
        }
        popover.behavior = .transient
        popover.delegate = self
        state.chooseFolder = { [weak self] in self?.chooseFolder() }
        state.useDefault = { [weak self] in
            guard let self else { return }
            UserDefaults.standard.removeObject(forKey: self.bookmark)
            self.connect()
        }
        state.retry = { [weak self] in self?.connect() }
        state.toggleLogin = { [weak self] in self?.toggleLogin() }
        let center = NotificationCenter.default
        for name in [
            NSNotification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange, .NSCalendarDayChanged,
        ] {
            center.addObserver(self, selector: #selector(reconcile), name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(reconcile),
            name: NSWorkspace.didWakeNotification, object: nil)
        connect()
    }

    private func connect() {
        generation += 1
        let current = generation
        observer?.stop()
        folder?.stopAccessingSecurityScopedResource()
        folder = nil
        show(Snapshot())
        let roots: [URL]
        if let data = UserDefaults.standard.data(forKey: bookmark) {
            var stale = false
            guard
                let url = try? URL(
                    resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                    relativeTo: nil, bookmarkDataIsStale: &stale),
                url.startAccessingSecurityScopedResource()
            else {
                inaccessible()
                return
            }
            folder = url
            if stale { try? remember(url) }
            let children = sessionFolders(in: url)
            roots = FileManager.default.fileExists(atPath: children[0].path) ? children : [url]
        } else {
            // FileManager's home points at the app container when sandboxed.
            guard let directory = getpwuid(getuid())?.pointee.pw_dir else {
                inaccessible()
                return
            }
            let home = URL(fileURLWithPath: String(cString: directory), isDirectory: true)
            roots = sessionFolders(in: home.appendingPathComponent(".codex"))
        }
        observer = UsageObserver(roots: roots) { [weak self] snapshot in
            DispatchQueue.main.async {
                guard let self, self.generation == current else { return }
                self.show(snapshot)
            }
        }
        observer?.start()
    }

    private func sessionFolders(in url: URL) -> [URL] {
        ["sessions", "archived_sessions"].map { url.appendingPathComponent($0, isDirectory: true) }
    }

    private func inaccessible() {
        var unavailable = Snapshot()
        unavailable.status = .inaccessible
        show(unavailable)
    }

    private func show(_ snapshot: Snapshot) {
        state.snapshot = snapshot
        item.button?.toolTip = snapshot.tooltip
        item.button?.setAccessibilityHelp(snapshot.tooltip)
    }

    @objc private func reconcile() { observer?.reconcile() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { toggle() }
        return true
    }

    @objc private func toggle() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = item.button else { return }
        state.loginEnabled = SMAppService.mainApp.status == .enabled
        let view = UsageView(state: state).onExitCommand { [weak self] in self?.popover.performClose(nil) }
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, self.popover.isShown else { return event }
            self.popover.performClose(nil)
            return nil
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        popover.contentViewController = nil
    }

    private func remember(_ url: URL) throws {
        let data = try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: bookmark)
    }

    private func chooseFolder() {
        popover.performClose(nil)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.prompt = "Observe"
        panel.message = "Choose your Codex home or sessions folder for read-only monitoring."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try remember(url)
            connect()
        } catch { NSApp.presentError(error) }
    }

    private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
            state.loginMessage =
                service.status == .requiresApproval ? "Allow Codex Usage in System Settings → Login Items." : nil
        } catch {
            state.loginMessage = "Couldn’t change launch at login. Check Login Items in System Settings."
        }
        state.loginEnabled = service.status == .enabled
    }

    func applicationWillTerminate(_ notification: Notification) {
        observer?.stop()
        folder?.stopAccessingSecurityScopedResource()
    }

}

@main
enum CodexUsageApp {
    @MainActor static func main() {
        let delegate = AppDelegate()
        let app = NSApplication.shared
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
