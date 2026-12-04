import HeadroomCore
import SwiftUI

@main
struct HeadroomApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            DashboardView()
                .environment(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("Headroom", id: "main") {
            MainWindow()
                .environment(model)
        }
        .defaultSize(width: 980, height: 680)
        .windowToolbarStyle(.unified)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

struct MenuBarLabel: View {
    let model: AppModel

    var body: some View {
        let symbol = model.level == .healthy ? "internaldrive" : "exclamationmark.triangle.fill"
        if model.prefs.showFreeInMenuBar, let disk = model.disk {
            Text("\(Image(systemName: symbol)) \(Format.menuBar(disk.available))")
                .monospacedDigit()
        } else {
            Image(systemName: symbol)
        }
    }
}
