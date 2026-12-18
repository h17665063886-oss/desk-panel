import SwiftUI
import UIKit
import Foundation

enum DebugProbe {
    static func write(_ geo: CGSize) {
        var lines: [String] = []
        lines.append("geo=\(Int(geo.width))x\(Int(geo.height))")
        lines.append("ui=\(Int(UI.size.width))x\(Int(UI.size.height)) landscape=\(UI.landscape)")
        lines.append("screen=\(Int(UIScreen.main.bounds.width))x\(Int(UIScreen.main.bounds.height))")
        if let sc = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            lines.append("scene=\(Int(sc.coordinateSpace.bounds.width))x\(Int(sc.coordinateSpace.bounds.height)) iface=\(sc.interfaceOrientation.rawValue)")
            lines.append("windows=" + sc.windows.map { String(describing: $0.frame) }.joined(separator: " | "))
        }
        let i = UI.insets
        lines.append(String(format: "insets=%.0f,%.0f,%.0f,%.0f", i.left, i.top, i.right, i.bottom))
        if let w = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.windows.first {
            lines.append("win=\(w.bounds) safe=\(w.safeAreaInsets)")
        }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("debug.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

struct DebugRender: View {
    @StateObject private var store = PanelStore()
    @State private var shot = false

    var body: some View {
        T.crust.ignoresSafeArea()
            .onAppear { store.start() }
            .task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !shot else { return }
                shot = true
                guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
                let size = CGSize(width: 844, height: 390)
                let pages: [AnyView] = [
                    AnyView(DashboardPage(store: store)),
                    AnyView(PlayerPage(store: store)),
                    AnyView(ControlPage(store: store))
                ]
                for (i, page) in pages.enumerated() {
                    let content = ZStack {
                        Backdrop(art: store.artwork)
                        page
                    }
                    .frame(width: size.width, height: size.height)
                    .environment(\.colorScheme, .dark)
                    let renderer = ImageRenderer(content: content)
                    renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
                    renderer.scale = 2
                    if let ui = renderer.uiImage, let data = ui.pngData() {
                        try? data.write(to: dir.appendingPathComponent("render_\(i).png"))
                    }
                }
                try? "ok".write(to: dir.appendingPathComponent("render_done.txt"), atomically: true, encoding: .utf8)
            }
    }
}
