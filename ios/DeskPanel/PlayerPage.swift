import SwiftUI
import UIKit
import Combine

// MARK: - 第 2 页：播放

struct PlayerPage: View {
    @ObservedObject var store: PanelStore
    @ObservedObject private var theme = ThemeManager.shared
    /// 预缓存播放列表后，切歌时先用本地曲目信息顶上（模拟），真实数据回来再对齐
    @State private var simPID: String? = nil
    @State private var simAt: Date? = nil
    /// 本地读秒：进度条只按内置计时器走，Mac 数据只做 4 次校准
    @State private var playPos: Double = 0
    @State private var playAt: Date = Date()
    @State private var playKey: String = ""
    @State private var playPlaying: Bool = false
    @State private var syncMarks: Set<Int> = []
    private let ticker = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    /// 与 Apple Music 一致：播放超过 3 秒时，「上一首」先回到本曲开头
    private let prevRestartAfter: Double = 3.0

    // 优先用 /api/stats 里的实时媒体（1 秒刷新，含 playing/pos/dur）；
    // media.json 只在换歌时更新一次，拿它当主数据会让进度条定在 0:00。
    private var m: MediaInfo? {
        if let s = store.stats?.media, !(s.title ?? "").isEmpty { return s }
        return store.media
    }

    private var simTrack: Track? {
        guard let pid = simPID else { return nil }
        return store.playlist?.tracks?.first { $0.pid == pid }
    }

    /// 随机播放/单曲循环时，下一首不是列表里的下一条，禁用本地模拟
    private var canSim: Bool {
        guard let pl = store.playlist else { return true }
        return !(pl.shuffle ?? false) && (pl.repeatMode ?? "off") == "off"
    }

    /// 模拟态只在真实曲目还没换过来时生效
    private var simOn: Bool {
        guard canSim, let t = simTrack else { return false }
        return (m?.title ?? "") != t.name
    }

    private var shownTitle: String { simOn ? (simTrack?.name ?? "未在播放") : (m?.title ?? "未在播放") }
    private var shownArtist: String { simOn ? (simTrack?.artist ?? "") : (m?.artist ?? "") }
    private var shownDur: Double { simOn ? (simTrack?.dur ?? 0) : (m?.dur ?? 0) }
    private var shownPos: Double { simOn ? 0 : playPos }
    private var shownPlaying: Bool { simOn ? true : (m?.playing ?? false) }

    private var currentPosition: Double { simOn ? 0 : (m?.pos ?? playPos) }
    private var willRestartCurrent: Bool { currentPosition > prevRestartAfter }

    private var shownArt: UIImage? {
        if simOn {
            guard let pid = simTrack?.pid else { return nil }
            return store.covers[pid]
        }
        return store.artwork
    }

    private var lyrics: [String] {
        if simOn { return [] }
        let raw = (store.media?.lyrics?.isEmpty == false ? store.media?.lyrics : m?.lyrics) ?? ""
        guard !raw.isEmpty else { return [] }
        return raw.split(separator: "\n").map(String.init)
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let pad: CGFloat = landscape ? 22 : 20

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    LinkChip(store: store)
                    SettingsButton(store: store)
                    Spacer()
                    Text("NOW PLAYING")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(2.4)
                        .foregroundStyle(T.faint)
                }

                if landscape {
                    Spacer(minLength: 0)
                    let coverSize = min(geo.size.height - 130, 260)
                    // 封面 + 信息整体作为一个块居中：限制块宽，左右留白相等
                    let side = max(UI.insets.left, UI.insets.right)
                    let availW = geo.size.width - 2 * (pad + side)
                    let groupW = min(availW, 660)
                    let rightW = max(240, groupW - coverSize - 26)
                    HStack(alignment: .top, spacing: 26) {
                        cover(size: coverSize)
                        VStack(alignment: .leading, spacing: 10) {
                            info
                            Spacer(minLength: 8)
                            progress
                            transport(spacing: 22)
                        }
                        // 右侧信息列与封面等高：曲名顶边贴封面顶边，控制按钮底边贴封面底边
                        .frame(width: rightW, height: coverSize, alignment: .topLeading)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    Spacer(minLength: 0)
                } else {
                    Spacer(minLength: 0)
                    cover(size: min(geo.size.width - 60, 260))
                        .frame(maxWidth: .infinity)
                    info
                    progress
                    transport(spacing: 24)
                    Spacer(minLength: 0)
                }
            }
            .pagePadding(pad)
            .onReceive(ticker) { _ in
                tickProgress()
                if let t = simAt, Date().timeIntervalSince(t) > 8 {
                    simPID = nil
                    simAt = nil
                }
            }
            .onChange(of: m?.title) { _, t in
                guard let t, let s = simTrack else { return }
                if t == s.name { simPID = nil; simAt = nil }
            }
        }
    }

    /// 每 0.25 秒本地累加；每首歌只在 5% / 30% / 55% / 80% 四个点与 Mac 对齐，
    /// 避免每秒被远端 pos 拽一下，读秒看起来一跳一跳。
    private func tickProgress() {
        guard !simOn, let m else { return }
        let dur = max(m.dur ?? 0, 1)
        let live = m.pos ?? 0
        let playing = m.playing ?? false
        let key = "\(m.title ?? "")|\(m.artist ?? "")"
        let now = Date()
        let targets = [0.05, 0.30, 0.55, 0.80]

        // 中途打开/换歌时，把已经过去的校准点标掉，避免连补好几次造成跳动
        func marks(upTo p: Double) -> Set<Int> {
            Set(targets.enumerated().filter { p >= dur * $0.element }.map { $0.offset })
        }

        if key != playKey {
            playKey = key
            playPos = live
            playAt = now
            playPlaying = playing
            syncMarks = marks(upTo: live)
            return
        }

        let dt = now.timeIntervalSince(playAt)
        if dt > 3 {
            // 从后台回来 / 定时器停过：直接跟 Mac 一次
            playPos = live
            syncMarks = marks(upTo: live)
        } else if playPlaying {
            playPos += dt
        }
        playAt = now

        // 用户拖了 Mac 侧进度条：差值过大就重置校准点
        if abs(live - playPos) > 8 {
            playPos = live
            syncMarks = marks(upTo: live)
        } else if playing {
            for (i, t) in targets.enumerated() where !syncMarks.contains(i) && playPos >= dur * t {
                playPos = live
                syncMarks.insert(i)
            }
        }
        if !playing && playPlaying {
            playPos = live
        }
        playPlaying = playing
        playPos = min(max(playPos, 0), dur)
    }

    private func cover(size: CGFloat) -> some View {
        Group {
            if let a = shownArt {
                Image(uiImage: a).resizable().scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 24).fill(T.surface0.opacity(0.7))
                    .overlay(Image(systemName: "music.note").font(.system(size: 40)).foregroundStyle(T.faint))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(T.surface1, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(shownTitle)
                .font(.system(size: 22, weight: .semibold))
                .lineLimit(2)
                .foregroundStyle(T.text)
            Text(shownArtist)
                .font(.system(size: 13))
                .foregroundStyle(T.dim)
            Text((shownPlaying ? "播放中" : "已暂停") + subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(T.faint)
            if !lyrics.isEmpty {
                threeLineLyrics
                    .padding(.top, 8)
            }
        }
    }

    private var subtitle: String {
        // 酷狗没有把播放列表同步过来，不能复用 Apple Music 的「播放列表 · 第 x / y 首」
        if m?.src == "kugou" {
            return " · " + (m?.pname ?? "酷狗音乐")
        }
        guard let p = store.playlist, let tracks = p.tracks, tracks.count > 0 else { return "" }
        let idx = currentIndex(in: tracks) + 1
        let name = p.name ?? p.list ?? "播放列表"
        return " · \(name) · 第 \(idx) / \(tracks.count) 首"
    }

    private func currentIndex(in tracks: [Track]) -> Int {
        let title = simOn ? (simTrack?.name ?? "") : (m?.title ?? "")
        let artist = simOn ? (simTrack?.artist ?? "") : (m?.artist ?? "")
        if let i = tracks.firstIndex(where: { $0.name == title && ($0.artist ?? "") == artist }) { return i }
        if let i = store.playlist?.cur?.index, i >= 0, i < tracks.count { return i }
        return 0
    }

    private func skip(_ dir: Int) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        // Apple Music 的「上一首」：播放超过 3 秒先重播当前曲，3 秒内才切上一首。
        // 发送独立 restart 指令，避免把「重播」误当成「切上一首」。
        if dir < 0, willRestartCurrent {
            store.send(["cmd": "restart"])
            return
        }

        guard let tracks = store.playlist?.tracks, !tracks.isEmpty else {
            store.send(["cmd": dir > 0 ? "next" : "prev"])
            return
        }
        if canSim {
            let base = currentIndex(in: tracks)
            let n = base + dir
            // 列表首/尾不硬夹：让 Apple Music 自己决定是停住、循环还是换队列
            if n >= 0, n < tracks.count {
                simPID = tracks[n].pid
                simAt = Date()
            }
        }
        store.send(["cmd": dir > 0 ? "next" : "prev"])
    }

    private var threeLineLyrics: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(lyrics.prefix(3).enumerated()), id: \.offset) { i, line in
                Text(line)
                    .font(.system(size: i == 0 ? 13 : 12, weight: i == 0 ? .medium : .regular))
                    .foregroundStyle(i == 0 ? T.text : T.faint)
                    .lineLimit(1)
            }
        }
    }

    private var progress: some View {
        let dur = max(shownDur, 1)
        let pos = min(shownPos, dur)
        return VStack(spacing: 4) {
            ProgressView(value: pos, total: dur)
                .progressViewStyle(.linear)
                .tint(T.blue)
            .frame(height: 5)
            HStack {
                Text(timeText(pos))
                Spacer()
                Text(timeText(dur))
            }
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(T.dim)
        }
        .padding(.top, 4)
    }

    private func transport(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            Button { skip(-1) } label: {
                Label("上一首", systemImage: "backward.fill")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 17))
                    .frame(width: 52, height: 52)
            }
            .nativeGlassButtonStyle()
            .buttonBorderShape(.circle)
            .tint(T.text)

            Button { store.send(["cmd": "toggle"]) } label: {
                Label(shownPlaying ? "暂停" : "播放",
                      systemImage: shownPlaying ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 24, weight: .semibold))
                    .frame(width: 74, height: 74)
            }
            .nativeGlassButtonStyle(prominent: true)
            .buttonBorderShape(.circle)
            .tint(T.blue)

            Button { skip(1) } label: {
                Label("下一首", systemImage: "forward.fill")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 17))
                    .frame(width: 52, height: 52)
            }
            .nativeGlassButtonStyle()
            .buttonBorderShape(.circle)
            .tint(T.text)
        }
    }

    private func timeText(_ s: Double) -> String {
        let t = Int(s.rounded())
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
