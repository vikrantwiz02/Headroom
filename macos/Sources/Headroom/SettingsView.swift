import AppKit
import HeadroomCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var openAtLogin = LoginItem.isEnabled
    @State private var loginMessage: String?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var prefs = model.prefs
        Form {
            Section("General") {
                Toggle("Open Headroom at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, on in
                        loginMessage = LoginItem.set(on)
                        openAtLogin = LoginItem.isEnabled
                        if LoginItem.needsApproval {
                            loginMessage = "Allow Headroom in System Settings, General, Login Items."
                        }
                    }
                if let loginMessage {
                    Text(loginMessage).font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Show free space in the menu bar", isOn: $prefs.showFreeInMenuBar)
            }

            Section("Automatic cleaning") {
                Toggle("Clean Go build leftovers every day", isOn: $prefs.autoCleanGoTemp)
                Toggle(isOn: $prefs.autoCleanWhenLow) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Quick clean by itself when space runs low")
                        Text("Removes only what your tools rebuild: build output, build caches and download caches. At most every 6 hours.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle("Notify me after an automatic clean", isOn: $prefs.notifyAfterAutoClean)
                Stepper(value: $prefs.lowSpaceGB, in: 5...200, step: 5) {
                    Text("Warn me when free space drops below \(prefs.lowSpaceGB) GB")
                }
                if let last = prefs.lastAutoClean {
                    LabeledContent("Last automatic clean", value: Format.relative(last))
                }
            }

            Section {
                ForEach(prefs.projectRoots, id: \.self) { root in
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(Format.abbreviate(root))
                        Spacer()
                        Button {
                            prefs.projectRoots.removeAll { $0 == root }
                            Task { await model.scanAll() }
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Stop looking in this folder")
                    }
                }
                Button("Add folder…", action: addFolder)
            } header: {
                Text("Project folders")
            } footer: {
                Text("Headroom looks for node_modules and .next folders inside these folders. It never deletes anything outside them, your temp folder, or tool caches.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section("History") {
                LabeledContent("Freed this month", value: Format.bytes(model.freedThisMonth))
                Button("Show activity in the Headroom window") {
                    model.route = .activity
                    openWindow(id: "main")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 600)
        .onAppear { openAtLogin = LoginItem.isEnabled }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders that contain your code projects."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.map(\.path).filter { !model.prefs.projectRoots.contains($0) }
        model.prefs.projectRoots += new
        Task { await model.scanAll() }
    }
}
