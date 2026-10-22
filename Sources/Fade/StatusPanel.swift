import AppKit
import SwiftUI

/// Fade's menu bar icon and the panel it opens. Built by hand rather than with
/// MenuBarExtra because macOS paints a flat material under every MenuBarExtra
/// window, which hides the Liquid Glass drawn inside it. This panel is fully
/// transparent, so the glass RootView draws is the only thing you see.
@MainActor
final class StatusPanel: NSObject, NSApplicationDelegate {
    static let cornerRadius: CGFloat = 14
    /// Posted each time the panel opens, so the composer can take focus.
    static let willShow = Notification.Name("FadePanelWillShow")

    private let store = Store.shared
    private var item: NSStatusItem!
    private var panel: GlassPanel!
    private var host: NSHostingView<AnyView>!
    private var clickOutside: Any?
    private var escape: Any?
    /// Where the panel's top edge sits while open. Kept so the panel grows and
    /// shrinks downward as tasks come and go, instead of creeping up.
    private var anchorTop: CGFloat = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading
        refreshLabel()

        // Sized by hand, not by AppKit. Letting the hosting view resize the
        // window itself (sizingOptions .preferredContentSize) crashed Fade:
        // a list that changed height fed a window resize back into layout
        // until the layout engine blew the stack. Now SwiftUI reports its
        // size and the panel is set to it once, only when it really changes.
        let root = RootView(store: store)
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                self?.fit(size)
            }
        host = NSHostingView(rootView: AnyView(root))
        host.sizingOptions = []
        host.wantsLayer = true
        host.layer?.backgroundColor = .clear

        panel = GlassPanel(contentRect: .zero,
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: true)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    // MARK: - Menu bar label

    /// Re-reads the count whenever the store changes it, the same way a
    /// SwiftUI view would.
    private func refreshLabel() {
        withObservationTracking {
            let image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: "Fade")
            image?.isTemplate = true
            item.button?.image = image
            let count = store.activeCount
            item.button?.title = store.showCountInMenuBar && count > 0 ? " \(count)" : ""
        } onChange: { [weak self] in
            Task { @MainActor in self?.refreshLabel() }
        }
    }

    // MARK: - Showing and hiding

    @objc private func toggle() {
        panel.isVisible ? hide() : show()
    }

    private func show() {
        guard let button = item.button, let buttonWindow = button.window else { return }
        NotificationCenter.default.post(name: Self.willShow, object: nil)

        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        anchorTop = buttonFrame.minY - 6
        let size = host.fittingSize
        panel.setContentSize(size)
        place(leftEdge: buttonFrame.minX)
        panel.makeKeyAndOrderFront(nil)
        // The shadow is traced from the window's pixels; redo it once the
        // glass has drawn so it hugs the rounded corners.
        DispatchQueue.main.async { self.panel.invalidateShadow() }

        clickOutside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
        escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            self?.hide()
            return nil
        }
    }

    private func hide() {
        panel.orderOut(nil)
        if let clickOutside { NSEvent.removeMonitor(clickOutside) }
        if let escape { NSEvent.removeMonitor(escape) }
        clickOutside = nil
        escape = nil
    }

    /// Hangs the panel below the menu bar icon, nudged left if it would run
    /// off the right edge of the screen.
    private func place(leftEdge: CGFloat) {
        let size = panel.frame.size
        var x = leftEdge
        if let screen = item.button?.window?.screen ?? NSScreen.main {
            x = min(x, screen.visibleFrame.maxX - size.width - 8)
        }
        panel.setFrameOrigin(NSPoint(x: x, y: anchorTop - size.height))
    }

    /// Keeps the top edge pinned under the menu bar icon so the panel grows
    /// and shrinks downward. Ignores sub-point jitter, which is what used to
    /// keep a resize bouncing between two sizes.
    private func fit(_ size: CGSize) {
        let current = panel.frame.size
        guard abs(current.width - size.width) > 0.5 || abs(current.height - size.height) > 0.5,
              size.width > 0, size.height > 0 else { return }
        guard panel.isVisible else {
            panel.setContentSize(size)
            return
        }
        panel.setFrame(NSRect(x: panel.frame.minX, y: anchorTop - size.height,
                              width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }
}

/// A borderless panel still has to opt in to taking keyboard focus, or the
/// composer can't be typed into.
private final class GlassPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
