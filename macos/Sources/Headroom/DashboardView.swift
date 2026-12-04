import HeadroomCore
import SwiftUI

/// The menu bar popover.
struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @State private var expanded: Set<CategoryID>
    @State private var pending: PendingDelete?
    @State private var listHeight: CGFloat = 360

    /// Tallest the list may grow before it scrolls, leaving room for the menu bar and the header.
    private var maxListHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 900
        return max(260, min(560, screen - 360))
    }

    init(initiallyExpanded: Set<CategoryID> = []) {
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        VStack(spacing: 0) {
            HeroPanel(compact: true) { request(model.quickCleanItems) }
                .padding([.horizontal, .top], 10)

            if let banner = model.banner {
                BannerView(banner: banner) { model.banner = nil }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Tier.allCases, id: \.self) { tier in
                        tierSection(tier)
                    }
                    emptyCategoriesNote
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(listHeight, 80), maxListHeight))

            bottomBar
        }
        .frame(width: 400)
        .animation(.snappy(duration: 0.25), value: model.banner)
        .animation(.snappy(duration: 0.25), value: model.selection.isEmpty)
        .animation(.snappy(duration: 0.25), value: pending?.id)
        .onAppear { model.refreshIfStale() }
    }

    // MARK: Sections

    private func visible(_ tier: Tier) -> [CategoryID] {
        model.categories(in: tier).filter { model.total($0) > 0 || model.scanning.contains($0) || $0.tier == .automatic }
    }

    @ViewBuilder
    private func tierSection(_ tier: Tier) -> some View {
        let ids = visible(tier)
        if !ids.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text(tier.title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(tier.note).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                        if index > 0 { Divider().padding(.leading, 46) }
                        CategoryDisclosure(id: id, expanded: binding(for: id), request: request,
                                           showAll: { show(id) })
                    }
                }
                .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.primary.opacity(0.07)))
            }
        }
    }

    @ViewBuilder
    private var emptyCategoriesNote: some View {
        let empty = CategoryID.allCases.filter { $0.tier != .automatic && model.total($0) == 0 && !model.scanning.contains($0) }
        if !empty.isEmpty, model.lastScan != nil {
            Text("Nothing to clean in \(ListFormatter.localizedString(byJoining: empty.map(\.title))).")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func binding(for id: CategoryID) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) },
                set: { on in if on { expanded.insert(id) } else { expanded.remove(id) } })
    }

    // MARK: Bottom: confirmation, selection or footer

    @ViewBuilder
    private var bottomBar: some View {
        Divider()
        if let pending {
            ConfirmBar(pending: pending, onCancel: { self.pending = nil }) {
                let items = pending.items
                self.pending = nil
                Task { await model.delete(items) }
            }
            .padding(12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if !model.selection.isEmpty {
            selectionBar
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
            footer
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(Format.count(model.selectedItems.count, "item")) selected")
                    .font(.system(size: 12, weight: .semibold))
                Text(Format.bytes(model.selectedBytes))
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer()
            Button("Clear") { model.selection.removeAll() }
                .controlSize(.regular)
            Button {
                request(model.selectedItems, forceConfirm: true)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.critical)
            .keyboardShortcut(.delete, modifiers: .command)
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if model.freedThisMonth > 0 {
                Label("Freed \(Format.bytes(model.freedThisMonth)) in \(Date().formatted(.dateTime.month(.wide)))",
                      systemImage: "leaf")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Text(model.lastScan.map { "Checked \(Format.relative($0))" } ?? "Checking your disk…")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Button { show(nil) } label: { Image(systemName: "macwindow") }
                .help("Open the Headroom window (⌘O)")
                .keyboardShortcut("o", modifiers: .command)
            Button {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            } label: { Image(systemName: "gearshape") }
                .help("Settings (⌘,)")
                .keyboardShortcut(",", modifiers: .command)
            Button { model.quit() } label: { Image(systemName: "power") }
                .help("Quit Headroom (⌘Q)")
                .keyboardShortcut("q", modifiers: .command)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
    }

    // MARK: Actions

    /// Rebuildable items go straight away; anything in "Review first" asks first.
    private func request(_ items: [CleanableItem]) { request(items, forceConfirm: false) }

    private func request(_ items: [CleanableItem], forceConfirm: Bool) {
        guard !items.isEmpty else { return }
        if forceConfirm || model.shouldConfirm(items) {
            pending = PendingDelete(items: items)
        } else {
            Task { await model.delete(items) }
        }
    }

    private func show(_ id: CategoryID?) {
        model.route = id.map { .category($0) } ?? .overview
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }
}

// MARK: - Hero

/// Free space, the 3D cylinder and the quick clean button, on a panel tinted by disk health.
struct HeroPanel: View {
    @Environment(AppModel.self) private var model
    var compact = false
    let onQuickClean: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(model.disk.map { Format.bytes($0.available) } ?? "–")
                    .font(.system(size: compact ? 30 : 42, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("free").font(.system(size: compact ? 14 : 17, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 0)
                rescanButton
            }
            Text(statusLine)
                .font(.system(size: compact ? 11.5 : 13))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.top, compact ? -6 : -8)

            if let disk = model.disk {
                StrataCylinder(segments: model.strata(), total: disk.total, warnAt: model.prefs.lowSpaceBytes,
                               height: compact ? 30 : 44)
                    .padding(.vertical, compact ? 4 : 6)
                legend(disk)
            }

            HStack(spacing: 10) {
                quickCleanButton
                Spacer(minLength: 0)
                Text("Warns below \(model.prefs.lowSpaceGB) GB")
                    .font(.system(size: compact ? 10.5 : 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.top, compact ? 2 : 4)
        }
        .foregroundStyle(.white)
        .padding(compact ? 14 : 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.heroGradient(for: model.level), in: RoundedRectangle(cornerRadius: compact ? 14 : 18, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    private var statusLine: String {
        guard let disk = model.disk else { return "Reading your disk…" }
        let base = "of \(Format.bytes(disk.total)) on \(model.volumeName)"
        switch model.level {
        case .healthy: return base
        case .low: return "Running low · \(base)"
        case .critical: return "Almost full · \(base)"
        }
    }

    private func legend(_ disk: DiskStatus) -> some View {
        let cleanable = model.reclaimableBytes
        let other = max(0, disk.used - cleanable)
        return HStack(spacing: compact ? 12 : 20) {
            legendItem(Swatch(color: Color(hex: 0x7F8A97), size: 9), "Apps & files", other)
            legendItem(Swatch(color: Theme.heroAccent(for: model.level), hatched: true, size: 9), "Cleanable", cleanable)
            legendItem(RoundedRectangle(cornerRadius: 2.5).strokeBorder(.white.opacity(0.5)).frame(width: 9, height: 9),
                       "Free", disk.available)
        }
        .font(.system(size: compact ? 10.5 : 12))
    }

    private func legendItem(_ mark: some View, _ label: String, _ bytes: Int64) -> some View {
        HStack(spacing: 5) {
            mark
            Text(label).foregroundStyle(.white.opacity(0.65))
            Text(compact ? Format.short(bytes) : Format.bytes(bytes)).monospacedDigit().foregroundStyle(.white.opacity(0.9))
        }
        .lineLimit(1)
    }

    private var rescanButton: some View {
        Button { Task { await model.scanAll() } } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 12, weight: .semibold))
                .rotationEffect(.degrees(model.isScanning ? 360 : 0))
                .animation(model.isScanning ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                           value: model.isScanning)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.white.opacity(0.75))
        .disabled(model.isScanning)
        .help(model.isScanning ? "Checking your disk…" : model.lastScan.map { "Checked \(Format.relative($0)). Check again" } ?? "Check again")
    }

    @ViewBuilder
    private var quickCleanButton: some View {
        let bytes = model.quickCleanBytes
        let busy = model.quickCleanItems.contains { model.busy.contains($0.category) }
        Button(action: onQuickClean) {
            HStack(spacing: 7) {
                if busy { ProgressView().controlSize(.small).tint(.black) } else { Image(systemName: "sparkles") }
                Text(busy ? "Cleaning…" : bytes > 0 ? "Quick clean \(Format.bytes(bytes))" : "Nothing to quick clean")
                    .font(.system(size: compact ? 12.5 : 14, weight: .semibold))
            }
            .foregroundStyle(Color(hex: 0x10252B))
            .padding(.horizontal, compact ? 13 : 16)
            .padding(.vertical, compact ? 7 : 9)
            .background(Theme.heroAccent(for: model.level), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(bytes == 0 || busy)
        .opacity(bytes == 0 ? 0.55 : 1)
        .help("Removes only what your tools rebuild by themselves: build output, build caches and download caches.")
    }
}

// MARK: - Category disclosure

struct CategoryDisclosure: View {
    @Environment(AppModel.self) private var model
    let id: CategoryID
    @Binding var expanded: Bool
    let request: ([CleanableItem]) -> Void
    let showAll: () -> Void
    private let previewLimit = 6

    var body: some View {
        let items = model.items(id)
        let scanning = model.scanning.contains(id)
        VStack(spacing: 0) {
            header(items: items, scanning: scanning)
            if expanded && !items.isEmpty {
                expandedList(items)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .clipped()
    }

    private func header(items: [CleanableItem], scanning: Bool) -> some View {
        let biggest = CategoryID.allCases.map { model.total($0) }.max() ?? 1
        let selectedCount = items.filter { model.selection.contains($0.id) }.count
        return Button {
            guard !items.isEmpty else { return }
            withAnimation(.snappy(duration: 0.25)) { expanded.toggle() }
        } label: {
            HStack(spacing: 10) {
                CategoryIcon(id: id)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(id.title).font(.system(size: 12.5, weight: .medium))
                        if selectedCount > 0 {
                            Text("\(selectedCount) selected")
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Theme.color(for: id).opacity(0.18), in: Capsule())
                                .foregroundStyle(Theme.color(for: id))
                        }
                    }
                    Text(subtitle(items: items, scanning: scanning))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    if model.total(id) > 0 {
                        ProportionBar(fraction: Double(model.total(id)) / Double(max(biggest, 1)), color: Theme.color(for: id))
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 8)
                if scanning && items.isEmpty {
                    ProgressView().controlSize(.small)
                } else if items.isEmpty {
                    Label("All clean", systemImage: "checkmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(Theme.success)
                        .help("All clean")
                } else {
                    Text(Format.bytes(model.total(id)))
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(model.total(id) > 0 ? .primary : .tertiary)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .opacity(items.isEmpty ? 0 : 1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(id.consequence)
    }

    private func subtitle(items: [CleanableItem], scanning: Bool) -> String {
        if items.isEmpty {
            if scanning { return "Checking…" }
            if id == .goTemp, let last = model.prefs.lastAutoClean { return "All clean. Last checked \(Format.relative(last))." }
            return "Nothing to clean"
        }
        if items.count == 1 { return id.summary }
        return "\(Format.count(items.count, "item")) · \(id.summary)"
    }

    private func expandedList(_ items: [CleanableItem]) -> some View {
        let allSelected = items.allSatisfy { model.selection.contains($0.id) }
        let busy = model.busy.contains(id)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(get: { allSelected }, set: { model.setSelected(items, $0) })) {
                    Text(allSelected ? "Deselect all" : "Select all").font(.system(size: 11))
                }
                .toggleStyle(.checkbox)
                Spacer()
                Button {
                    request(items)
                } label: {
                    Label(busy ? "Cleaning…" : "Clean all \(Format.bytes(model.total(id)))", systemImage: "trash")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
                .disabled(busy)
            }
            .padding(.leading, 46)
            .padding(.trailing, 10)
            .padding(.vertical, 6)

            ForEach(items.prefix(previewLimit)) { item in
                ItemRow(item: item) { request([item]) }
            }
            if items.count > previewLimit {
                Button(action: showAll) {
                    Text("Show all \(items.count) in the Headroom window")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.link)
                .padding(.leading, 46)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(id.consequence)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .padding(.leading, 46)
                .padding(.trailing, 10)
                .padding(.bottom, 9)
                .padding(.top, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .background(.primary.opacity(0.025))
    }
}

/// One file or folder: tick it, show it in Finder, or delete just this one.
struct ItemRow: View {
    @Environment(AppModel.self) private var model
    let item: CleanableItem
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        let selected = model.selection.contains(item.id)
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { selected }, set: { _ in model.toggle(item) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help(selected ? "Deselect" : "Select to delete with others")
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(model.displayName(item)).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                    if model.isInUse(item) {
                        Text("open").font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 4).padding(.vertical, 0.5)
                            .background(Theme.warning.opacity(0.18), in: Capsule())
                            .foregroundStyle(Theme.warning)
                            .help("This app is running. Quit it before cleaning its cache for the best result.")
                    }
                }
                Text(item.location).font(.system(size: 10)).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                Text(Format.bytes(item.bytes)).font(.system(size: 11, weight: .medium)).monospacedDigit()
                Text(item.isCommand ? "via \(commandName)" : Format.age(item.lastUsed))
                    .font(.system(size: 9.5)).foregroundStyle(.tertiary)
            }
            HStack(spacing: 6) {
                Button { model.reveal(item) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Show in Finder")
                TrashButton(busy: model.busy.contains(item.category),
                            help: item.action == .moveToTrash ? "Move to Trash" : "Delete this one") { onDelete() }
            }
            .opacity(hovering ? 1 : 0.55)
        }
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .padding(.vertical, 5)
        .background(hovering ? Theme.rowHover : .clear)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Show in Finder") { model.reveal(item) }
            Button("Copy Path") { model.copyPaths([item]) }
            Divider()
            Button(item.action == .moveToTrash ? "Move to Trash" : "Delete", role: .destructive, action: onDelete)
        }
    }

    private var commandName: String {
        if case .runCommand(let exe, let args) = item.action { return ([exe.lastPathComponent] + args.prefix(1)).joined(separator: " ") }
        return ""
    }
}

/// Inline confirmation, used inside the popover where system alerts would close it.
struct ConfirmBar: View {
    let pending: PendingDelete
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(pending.title).font(.system(size: 12.5, weight: .semibold))
            VStack(alignment: .leading, spacing: 3) {
                ForEach(pending.consequences.prefix(4), id: \.self) { line in
                    Text("• " + line).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !pending.trashOnly {
                    Text("Deleted items do not go to the Trash.").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button(pending.actionTitle, role: .destructive, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.critical)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
