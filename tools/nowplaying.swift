// nowplaying — MediaRemote bridge for the desk panel
// usage: nowplaying info [artDir]   -> JSON on stdout
//        nowplaying cmd play|pause|toggle|next|prev
//        nowplaying keys            -> raw key dump (debug)
import Foundation

typealias GetInfoFn = @convention(c) (DispatchQueue, @escaping ([String: Any]) -> Void) -> Void
typealias IsPlayingFn = @convention(c) (DispatchQueue, @escaping (Bool) -> Void) -> Void
typealias SendCmdFn = @convention(c) (UInt32, NSDictionary?) -> Bool

let MR_PATH = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"

func out(_ dict: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])) ?? Data("{}".utf8)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

let args = CommandLine.arguments
let mode = args.count > 1 ? args[1] : "info"

guard let h = dlopen(MR_PATH, RTLD_NOW) else {
    out(["ok": false, "error": "dlopen failed"])
    exit(2)
}

let CMD_MAP: [String: UInt32] = [
    "play": 0, "pause": 1, "toggle": 2, "playpause": 2, "stop": 3,
    "next": 4, "prev": 5, "previous": 5,
]

if mode == "cmd" {
    let name = args.count > 2 ? args[2].lowercased() : "toggle"
    guard let code = CMD_MAP[name], let sym = dlsym(h, "MRMediaRemoteSendCommand") else {
        out(["ok": false, "error": "bad command"])
        exit(3)
    }
    let send = unsafeBitCast(sym, to: SendCmdFn.self)
    let ok = send(code, nil)
    out(["ok": ok, "cmd": name])
    exit(ok ? 0 : 4)
}

guard let infoSym = dlsym(h, "MRMediaRemoteGetNowPlayingInfo") else {
    out(["ok": false, "error": "MRMediaRemoteGetNowPlayingInfo missing"])
    exit(5)
}
let getInfo = unsafeBitCast(infoSym, to: GetInfoFn.self)

var info: [String: Any] = [:]
let sem = DispatchSemaphore(value: 0)
getInfo(DispatchQueue.global(qos: .userInitiated)) { d in
    info = d
    sem.signal()
}
_ = sem.wait(timeout: .now() + 3)

if mode == "keys" {
    out(["keys": info.keys.sorted()])
    exit(0)
}

var playing = false
if let pSym = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") {
    let f = unsafeBitCast(pSym, to: IsPlayingFn.self)
    let s2 = DispatchSemaphore(value: 0)
    f(DispatchQueue.global(qos: .userInitiated)) { p in
        playing = p
        s2.signal()
    }
    _ = s2.wait(timeout: .now() + 2)
}

func str(_ k: String) -> String {
    return (info[k] as? String) ?? ""
}
func num(_ k: String) -> Double {
    if let n = info[k] as? NSNumber { return n.doubleValue }
    if let d = info[k] as? Double { return d }
    return 0
}

let title = str("kMRMediaRemoteNowPlayingInfoTitle")
let artist = str("kMRMediaRemoteNowPlayingInfoArtist")
let album = str("kMRMediaRemoteNowPlayingInfoAlbum")
let duration = num("kMRMediaRemoteNowPlayingInfoDuration")
let elapsed = num("kMRMediaRemoteNowPlayingInfoElapsedTime")
let rate = num("kMRMediaRemoteNowPlayingInfoPlaybackRate")

var artHash = ""
let artDir = args.count > 2 ? args[2] : NSTemporaryDirectory() + "deskpanel-art"
if let art = info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data, art.count > 64 {
    var hash: UInt64 = 0xcbf29ce484222325
    art.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
        for byte in buf {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
    }
    artHash = String(format: "%016llx", hash)
    let fm = FileManager.default
    try? fm.createDirectory(atPath: artDir, withIntermediateDirectories: true)
    let path = artDir + "/" + artHash + ".img"
    if !fm.fileExists(atPath: path) {
        try? art.write(to: URL(fileURLWithPath: path))
        // keep only the most recent few
        if let files = try? fm.contentsOfDirectory(atPath: artDir), files.count > 6 {
            let sorted = files.sorted()
            for f in sorted.prefix(files.count - 4) {
                try? fm.removeItem(atPath: artDir + "/" + f)
            }
        }
    }
}

out([
    "ok": true,
    "playing": playing,
    "rate": rate,
    "title": title,
    "artist": artist,
    "album": album,
    "duration": duration,
    "elapsed": elapsed,
    "art": artHash,
    "artDir": artDir,
])
