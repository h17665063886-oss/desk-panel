import Foundation
import CoreGraphics
import Darwin

// 屏幕亮度：macOS 没有 brightness 命令行工具，直接走 DisplayServices 私有 API。
// 用法：brightness get | brightness set 0.65
let libPath = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
guard let h = dlopen(libPath, RTLD_NOW) else { print("err:dlopen"); exit(2) }
typealias GetT = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
typealias SetT = @convention(c) (CGDirectDisplayID, Float) -> Int32
guard let gs = dlsym(h, "DisplayServicesGetBrightness"), let ss = dlsym(h, "DisplayServicesSetBrightness") else {
    print("err:dlsym"); exit(3)
}
let getB = unsafeBitCast(gs, to: GetT.self)
let setB = unsafeBitCast(ss, to: SetT.self)

var count: UInt32 = 0
CGGetActiveDisplayList(0, nil, &count)
var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
CGGetActiveDisplayList(count, &ids, &count)
let main = CGMainDisplayID()
let ordered = [main] + ids.filter { $0 != main }

let args = CommandLine.arguments
if args.count >= 2 && args[1] == "get" {
    for d in ordered {
        var v: Float = 0
        if getB(d, &v) == 0 { print(String(format: "%.3f", v)); exit(0) }
    }
    print("err:get"); exit(4)
}
if args.count >= 3 && args[1] == "set", let want = Float(args[2]) {
    var okAll = true
    for d in ordered {
        if setB(d, max(0, min(1, want))) != 0 { okAll = false }
    }
    print(okAll ? "ok" : "err:set"); exit(okAll ? 0 : 5)
}
print("usage: brightness get | set 0..1")
exit(1)
