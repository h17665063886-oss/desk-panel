import Foundation

typealias GetInfoFn = @convention(c) (DispatchQueue, @escaping ([String: Any]) -> Void) -> Void
typealias IsPlayingFn = @convention(c) (DispatchQueue, @escaping (Bool) -> Void) -> Void

let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
guard let h = dlopen(path, RTLD_NOW) else {
    print("dlopen failed")
    exit(2)
}
guard let sym = dlsym(h, "MRMediaRemoteGetNowPlayingInfo") else {
    print("symbol missing")
    exit(3)
}
let getInfo = unsafeBitCast(sym, to: GetInfoFn.self)
let sem = DispatchSemaphore(value: 0)
getInfo(DispatchQueue.global(qos: .userInitiated)) { info in
    print("KEYS:", info.keys.sorted().joined(separator: ","))
    for (k, v) in info.sorted(by: { $0.key < $1.key }) {
        if let d = v as? Data {
            print(k, "= <data", d.count, "bytes>")
        } else {
            print(k, "=", String(describing: v).prefix(60))
        }
    }
    sem.signal()
}
_ = sem.wait(timeout: .now() + 4)

if let sym2 = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") {
    let f2 = unsafeBitCast(sym2, to: IsPlayingFn.self)
    let s2 = DispatchSemaphore(value: 0)
    f2(DispatchQueue.global()) { playing in
        print("IS_PLAYING:", playing)
        s2.signal()
    }
    _ = s2.wait(timeout: .now() + 3)
} else {
    print("is_playing symbol missing")
}
