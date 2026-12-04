import AppKit
import SwiftUI

/// Developer aid: `HEADROOM_SNAPSHOT=/some/dir Headroom.app/Contents/MacOS/Headroom` scans the disk,
/// renders the dashboard and settings in light and dark mode to PNGs, and quits. Nothing is cleaned.
@MainActor
enum Snapshot {
    static let directory = ProcessInfo.processInfo.environment["HEADROOM_SNAPSHOT"]
    static var isActive: Bool { directory != nil }

    static func run(model: AppModel) async {
        guard let directory else { return }
        let out = URL(fileURLWithPath: directory)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        await model.scanAll()
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            render(DashboardView().environment(model), appearance: appearance,
                   to: out.appendingPathComponent("dashboard-\(name).png"))
            render(SettingsView().environment(model), appearance: appearance,
                   to: out.appendingPathComponent("settings-\(name).png"))
            for (page, route) in [("overview", Route.overview), ("activity", .activity), ("nodemodules", .category(.nodeModules))] {
                model.route = route
                render(MainWindow().environment(model).frame(width: 1080, height: 720), appearance: appearance,
                       to: out.appendingPathComponent("window-\(page)-\(name).png"))
            }
            if name == "light" {
                // Popover with a category opened and a few items ticked.
                model.selection = Set(model.items(.nodeModules).prefix(3).map(\.id))
                render(DashboardView(initiallyExpanded: [.nodeModules, .appCaches]).environment(model), appearance: appearance,
                       to: out.appendingPathComponent("dashboard-expanded-\(name).png"))
                render(VStack(spacing: 0) {
                    CategoryDisclosure(id: .nodeModules, expanded: .constant(true), request: { _ in }, showAll: {})
                    Divider()
                    CategoryDisclosure(id: .appCaches, expanded: .constant(true), request: { _ in }, showAll: {})
                }.frame(width: 376).environment(model), appearance: appearance,
                       to: out.appendingPathComponent("rows-\(name).png"))
                model.selection = []
            }
        }
        print("login item enabled: \(LoginItem.isEnabled), needs approval: \(LoginItem.needsApproval)")
        print("wrote snapshots to \(out.path)")
        exit(0)
    }

    private static func render(_ view: some View, appearance: NSAppearance.Name, to url: URL) {
        let backdrop = appearance == .darkAqua ? Color(white: 0.17) : Color(white: 0.96)
        let host = NSHostingView(rootView: view.background(backdrop))
        host.appearance = NSAppearance(named: appearance)
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = appearance == .darkAqua ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.96, alpha: 1)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        // Let layout and animations settle before capturing.
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        host.layoutSubtreeIfNeeded()
        host.display()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
    }
}
