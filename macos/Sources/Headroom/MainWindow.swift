import Charts
import HeadroomCore
import SwiftUI

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @State private var pending: PendingDelete?
    @State private var sidebarVisible = true

    var body: some View {
        HStack(spacing: 0) {
            if sidebarVisible {
                Sidebar()
                    .frame(width: 256)
                    .transition(.move(edge: .leading))
                Divider()
            }
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipped()
        .frame(minWidth: 820, minHeight: 560)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    withAnimation(.easeInOut(duration: 0.22)) { sidebarVisible.toggle() }
                } label: {
                    Label(sidebarVisible ? "Hide sidebar" : "Show sidebar", systemImage: "sidebar.left")
                }
                .help(sidebarVisible ? "Hide sidebar (⌃⌘S)" : "Show sidebar (⌃⌘S)")
                .keyboardShortcut("s", modifiers: [.control, .command])
            }
        }
        .confirmationDialog(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            presenting: pending) { pending in
            Button(pending.actionTitle, role: .destructive) {
                Task { await model.delete(pending.items) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text((pending.consequences + (pending.trashOnly ? [] : ["Deleted items do not go to the Trash."])).joined(separator: "\n"))
        }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            model.refreshIfStale()
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }

    private var detail: some View {
        VStack(spacing: 0) {
            if let banner = model.banner {
                BannerView(banner: banner) { model.banner = nil }
                    .padding([.horizontal, .top], 16)
            }
            switch model.route ?? .overview {
            case .overview: OverviewPage(request: request)
            case .activity: ActivityPage()
            case .category(let id): CategoryPage(id: id, request: request).id(id)
            }
        }
        .animation(.snappy, value: model.banner)
    }

    private func request(_ items: [CleanableItem]) {
        guard !items.isEmpty else { return }
        if model.shouldConfirm(items) || items.count > 1 {
            pending = PendingDelete(items: items)
        } else {
            Task { await model.delete(items) }
        }
    }
}

/// Native sidebar material behind the custom sidebar.
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// A fixed sidebar: sections never collapse, so nothing jumps while you move around.
struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    private var order: [Route] {
        [.overview, .activity] + Tier.allCases.flatMap { model.categories(in: $0).map(Route.category) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                SidebarButton(route: .overview, title: "Overview", symbol: "gauge.with.dots.needle.33percent")
                SidebarButton(route: .activity, title: "Activity", symbol: "clock.arrow.circlepath")
                ForEach(Tier.allCases, id: \.self) { tier in
                    Text(tier.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.top, 14)
                        .padding(.bottom, 3)
                    ForEach(model.categories(in: tier), id: \.self) { id in
                        SidebarButton(route: .category(id), category: id)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        }
        .background(SidebarMaterial().ignoresSafeArea())
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onMoveCommand { direction in
            guard let current = model.route, let index = order.firstIndex(of: current) else { return }
            switch direction {
            case .up: model.route = order[max(0, index - 1)]
            case .down: model.route = order[min(order.count - 1, index + 1)]
            default: break
            }
        }
    }
}

struct SidebarButton: View {
    @Environment(AppModel.self) private var model
    let route: Route
    var title: String = ""
    var symbol: String = ""
    var category: CategoryID?
    @State private var hovering = false

    var body: some View {
        let selected = model.route == route
        Button {
            model.route = route
        } label: {
            HStack(spacing: 9) {
                if let category {
                    CategoryIcon(id: category, size: 20)
                    Text(category.title).lineLimit(1)
                    Spacer(minLength: 4)
                    if model.scanning.contains(category) && model.items(category).isEmpty {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text(Format.bytes(model.total(category)))
                            .font(.system(size: 11)).monospacedDigit()
                            .foregroundStyle(model.total(category) > 0 ? .secondary : .tertiary)
                    }
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                        .frame(width: 20)
                    Text(title)
                    Spacer(minLength: 0)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(selected ? Color.primary.opacity(0.11) : hovering ? Color.primary.opacity(0.05) : .clear,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Overview

struct OverviewPage: View {
    @Environment(AppModel.self) private var model
    let request: ([CleanableItem]) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HeroPanel { request(model.quickCleanItems) }
                breakdown
                trend
                biggest
            }
            .padding(24)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Overview")
    }

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What you can clean").font(.title3.weight(.semibold))
            if model.disk != nil {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10, alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(CategoryID.allCases.filter { model.total($0) > 0 }.sorted { model.total($0) > model.total($1) }, id: \.self) { id in
                        CategoryChip(id: id)
                    }
                }
            }
        }
    }

    private var trend: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Free space, last 30 days").font(.title3.weight(.semibold))
                Spacer()
                Text("Dashed line: warning level").font(.caption).foregroundStyle(.secondary)
            }
            if model.samples.count < 2 {
                Text("The chart fills in as Headroom checks your disk, about every half hour.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                Chart {
                    ForEach(model.samples, id: \.date) { sample in
                        AreaMark(x: .value("Time", sample.date), y: .value("Free GB", Double(sample.available) / 1e9))
                            .foregroundStyle(LinearGradient(colors: [Theme.color(for: .nextBuild).opacity(0.35), .clear],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", sample.date), y: .value("Free GB", Double(sample.available) / 1e9))
                            .foregroundStyle(Theme.color(for: .nextBuild))
                            .interpolationMethod(.monotone)
                    }
                    RuleMark(y: .value("Warning", Double(model.prefs.lowSpaceGB)))
                        .foregroundStyle(Theme.warning)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                .chartYAxisLabel("GB free")
                .frame(height: 170)
            }
        }
    }

    private var biggest: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Biggest things you can clean").font(.title3.weight(.semibold))
            if model.largestItems.isEmpty {
                Text(model.isScanning ? "Checking your disk…" : "Nothing to clean right now.")
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(model.largestItems.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().padding(.leading, 44) }
                    HStack(spacing: 12) {
                        CategoryIcon(id: item.category, size: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.displayName(item)).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text("\(item.category.title) · \(item.location)")
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Text(Format.age(item.lastUsed)).font(.system(size: 11)).foregroundStyle(.tertiary)
                        Text(Format.bytes(item.bytes)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                            .frame(width: 80, alignment: .trailing)
                        Button { model.reveal(item) } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.borderless).help("Show in Finder")
                        TrashButton(busy: model.busy.contains(item.category), help: "Delete this one") { request([item]) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("Open \(item.category.title)") { model.route = .category(item.category) }
                        Button("Show in Finder") { model.reveal(item) }
                        Button("Copy Path") { model.copyPaths([item]) }
                    }
                }
            }
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

// MARK: - Category page

struct CategoryPage: View {
    @Environment(AppModel.self) private var model
    let id: CategoryID
    let request: ([CleanableItem]) -> Void
    @State private var selection: Set<String> = []
    @State private var search = ""
    @State private var sortOrder = [KeyPathComparator(\CleanableItem.bytes, order: .reverse)]

    private var items: [CleanableItem] {
        let all = model.items(id)
        let filtered = search.isEmpty ? all : all.filter {
            model.displayName($0).localizedCaseInsensitiveContains(search) || $0.location.localizedCaseInsensitiveContains(search)
        }
        return filtered.sorted(using: sortOrder)
    }

    private var selectedItems: [CleanableItem] { model.items(id).filter { selection.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 14)
            Divider()
            if model.items(id).isEmpty {
                emptyState
            } else {
                table
            }
        }
        .navigationTitle(id.title)
        .searchable(text: $search, placement: .toolbar, prompt: "Filter \(id.title)")
        .toolbar {
            ToolbarItemGroup {
                Button { model.reveal(selectedItems) } label: { Label("Show in Finder", systemImage: "magnifyingglass") }
                    .disabled(selectedItems.isEmpty)
                    .help("Show selected in Finder")
                Button { Task { await model.scanAll() } } label: { Label("Check again", systemImage: "arrow.clockwise") }
                    .disabled(model.isScanning)
                    .help("Check your disk again")
            }
        }
        .onChange(of: model.items(id).map(\.id)) { _, ids in selection.formIntersection(ids) }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            CategoryIcon(id: id, size: 46)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(Format.bytes(model.total(id)))
                        .font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(Format.count(model.items(id).count, "item")).foregroundStyle(.secondary)
                }
                Text(id.summary).font(.callout)
                Label(id.consequence, systemImage: id.tier == .review ? "exclamationmark.circle" : "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(id.tier == .review ? Theme.warning : .secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                Button {
                    request(model.items(id))
                } label: {
                    Label(model.busy.contains(id) ? "Cleaning…" : "Clean all", systemImage: "trash")
                        .frame(minWidth: 110)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(id.tier == .review ? Theme.critical : Theme.color(for: id))
                .disabled(model.items(id).isEmpty || model.busy.contains(id))

                Button {
                    request(selectedItems)
                } label: {
                    Text(selectedItems.isEmpty ? "Delete selected" : "Delete \(selectedItems.count) selected (\(Format.bytes(selectedItems.reduce(0) { $0 + $1.bytes })))")
                }
                .disabled(selectedItems.isEmpty || model.busy.contains(id))
            }
        }
    }

    private var table: some View {
        Table(items, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { item in
                HStack(spacing: 6) {
                    Text(model.displayName(item)).fontWeight(.medium)
                    if model.isInUse(item) {
                        Text("open").font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 4).padding(.vertical, 0.5)
                            .background(Theme.warning.opacity(0.18), in: Capsule())
                            .foregroundStyle(Theme.warning)
                            .help("This app is running. Quit it before cleaning its cache.")
                    }
                }
            }
            .width(min: 160, ideal: 220)
            TableColumn("Location", value: \.location) { item in
                Text(item.location).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            .width(min: 160, ideal: 300)
            TableColumn("Last used", value: \.sortDate) { item in
                Text(item.lastUsed.map { Format.relative($0) } ?? "–").foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 120)
            TableColumn("Size", value: \.bytes) { item in
                Text(Format.bytes(item.bytes)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 90)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            let chosen = model.items(id).filter { ids.contains($0.id) }
            Button("Show in Finder") { model.reveal(chosen) }
            Button(chosen.count == 1 ? "Copy Path" : "Copy Paths") { model.copyPaths(chosen) }
            Divider()
            Button(chosen.allSatisfy { $0.action == .moveToTrash } ? "Move to Trash" : "Delete…", role: .destructive) {
                request(chosen)
            }
        } primaryAction: { ids in
            model.reveal(model.items(id).filter { ids.contains($0.id) })
        }
        .onDeleteCommand { request(selectedItems) }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(model.scanning.contains(id) ? "Checking…" : "Nothing to clean", systemImage: id.symbol)
        } description: {
            Text(model.scanning.contains(id) ? "Measuring \(id.title.lowercased())." : "Headroom found no \(id.title.lowercased()) worth cleaning.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Activity

struct ActivityPage: View {
    @Environment(AppModel.self) private var model

    private var lastThirtyDays: [HistoryEntry] {
        model.entries.filter { Date().timeIntervalSince($0.date) < 30 * 86_400 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                stats
                chart
                list
            }
            .padding(24)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Activity")
    }

    private var stats: some View {
        let total = model.entries.reduce(0) { $0 + $1.freedBytes }
        let automatic = model.entries.filter(\.automatic).reduce(0) { $0 + $1.freedBytes }
        return HStack(spacing: 34) {
            stat("This month", Format.bytes(model.freedThisMonth))
            stat("All time", Format.bytes(total))
            stat("Cleaned for you automatically", Format.bytes(automatic))
            stat("Cleanups", "\(model.entries.count)")
            Spacer()
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var chart: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Space freed, last 30 days").font(.title3.weight(.semibold))
            if lastThirtyDays.isEmpty {
                Text("Cleanups will show up here, by day and by kind.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                Chart(lastThirtyDays) { entry in
                    BarMark(x: .value("Day", entry.date, unit: .day), y: .value("GB", Double(entry.freedBytes) / 1e9))
                        .foregroundStyle(by: .value("Kind", entry.category.title))
                }
                .chartForegroundStyleScale(domain: CategoryID.allCases.map(\.title),
                                           range: CategoryID.allCases.map { Theme.color(for: $0) })
                .chartYAxisLabel("GB")
                .frame(height: 180)
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("History").font(.title3.weight(.semibold))
            if model.entries.isEmpty {
                Text("Nothing cleaned yet.").foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(model.entries.prefix(60).enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Divider().padding(.leading, 44) }
                    HStack(spacing: 12) {
                        CategoryIcon(id: entry.category, size: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.category.title).font(.system(size: 13, weight: .medium))
                            Text(detail(entry)).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(Format.bytes(entry.freedBytes)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                            .frame(width: 80, alignment: .trailing)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func detail(_ entry: HistoryEntry) -> String {
        var parts: [String] = [entry.automatic ? "Automatic" : "By you"]
        if let n = entry.itemCount { parts.append(Format.count(n, "item")) }
        if entry.category == .largeDownloads { parts.append("moved to the Trash") }
        return parts.joined(separator: " · ")
    }
}

/// A category on the overview: icon, name, size and its share of everything cleanable. Click to open.
struct CategoryChip: View {
    @Environment(AppModel.self) private var model
    let id: CategoryID
    @State private var hovering = false

    var body: some View {
        Button { model.route = .category(id) } label: {
            HStack(spacing: 10) {
                CategoryIcon(id: id, size: 30)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(id.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(Format.bytes(model.total(id))).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    }
                    ProportionBar(fraction: Double(model.total(id)) / Double(max(model.reclaimableBytes, 1)),
                                  color: Theme.color(for: id))
                }
            }
            .padding(10)
            .background(.quaternary.opacity(hovering ? 0.55 : 0.3), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open \(id.title)")
    }
}
