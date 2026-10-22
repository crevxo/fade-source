import SwiftUI

@main
struct FadeApp: App {
    @NSApplicationDelegateAdaptor(StatusPanel.self) private var panel

    init() {
        // Fires and forgets on a background task; never delays the app opening.
        Updater.shared.checkOnce()
    }

    // The menu bar icon and its panel live in StatusPanel. A stock
    // MenuBarExtra window can't show real Liquid Glass: macOS paints its own
    // flat material underneath whatever the app draws.
    var body: some Scene {
        Settings { EmptyView() }
    }
}
