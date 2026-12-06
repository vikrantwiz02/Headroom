import AppKit
import HeadroomCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var openAtLogin = LoginItem.isEnabled
    @State private var loginMessage: String?
    @State private var watchMessage: String?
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
                Text("Headroom looks for node_modules folders, .next folders and Python environments inside these folders. It never deletes anything outside them, your temp folder, tool caches, or the folders you watch.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                ForEach(prefs.watchedFolders, id: \.self) { folder in
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(Format.abbreviate(folder))
                        Spacer()
                        if !prefs.isAllowedWatchedFolder(URL(fileURLWithPath: folder)) {
                            Text("Ignored").font(.caption).foregroundStyle(.secondary)
                                .help("Headroom never watches this folder.")
                        }
                        Button {
                            prefs.watchedFolders.removeAll { $0 == folder }
                            watchMessage = nil
                            Task { await model.scanAll() }
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Stop watching this folder")
                    }
                }
                Button("Watch a folder…", action: addWatchedFolder)
                if let watchMessage {
                    Text(watchMessage).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Folders to watch")
            } footer: {
                Text("Each file or folder over 5 MB directly inside these folders is listed under Folders you choose, for you to review. They are removed for good, so only watch folders whose contents can be recreated, such as a tool's own cache.")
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

    private func addWatchedFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Watch"
        // Tool caches usually live in hidden folders such as ~/.surrogent, so show them.
        panel.showsHiddenFiles = true
        panel.message = "Choose folders whose contents can be recreated, such as a tool's own cache."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        let refused = panel.urls.filter { !model.prefs.isAllowedWatchedFolder($0) }
        let new = panel.urls.filter { model.prefs.isAllowedWatchedFolder($0) }.map(\.path)
            .filter { !model.prefs.watchedFolders.contains($0) }
        model.prefs.watchedFolders += new
        watchMessage = refused.isEmpty ? nil
            : "Not added: \(ListFormatter.localizedString(byJoining: refused.map { Format.abbreviate($0.path) })). "
            + "Headroom never watches system or personal folders, project, temp or cache folders, or a folder that contains one."
        if !new.isEmpty { Task { await model.scanAll() } }
    }
}
