import SwiftUI

@main
struct FadeApp: App {
    @State private var store = Store.shared

    var body: some Scene {
        MenuBarExtra {
            RootView(store: store)
        } label: {
            if store.showCountInMenuBar && store.activeCount > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark.circle")
                    Text("\(store.activeCount)")
                }
            } else {
                Image(systemName: "checkmark.circle")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
