import Foundation
import CoreAudio
import CoreGraphics
import Darwin

// 媒体控制常驻小工具：从 stdin 读一行命令，执行后把最新状态以一行 JSON 写回 stdout。
// 用法：<id> VOL 60 | <id> MUTE 1 | <id> BRIGHT 70 | <id> GET | <id> QUIT
// 回复会带回同一个 id，方便常驻服务端把响应配对。
// 常驻进程避免了每次 osascript / 命令行启动带来的约 50–200ms 延迟。

let libPath = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
var dsHandle: UnsafeMutableRawPointer?
var getBrightnessFn: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32)?
var setBrightnessFn: (@convention(c) (CGDirectDisplayID, Float) -> Int32)?
if let h = dlopen(libPath, RTLD_NOW) {
    dsHandle = h
    if let gs = dlsym(h, "DisplayServicesGetBrightness") {
        getBrightnessFn = unsafeBitCast(gs, to: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)
    }
    if let ss = dlsym(h, "DisplayServicesSetBrightness") {
        setBrightnessFn = unsafeBitCast(ss, to: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)
    }
}

func displayIDs() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(max(count, 1)))
    CGGetActiveDisplayList(count, &ids, &count)
    let main = CGMainDisplayID()
    return [main] + ids.filter { $0 != main }
}

func readBrightness() -> Int? {
    guard let getB = getBrightnessFn else { return nil }
    for d in displayIDs() {
        var v: Float = 0
        if getB(d, &v) == 0 { return Int((max(0, min(1, v)) * 100).rounded()) }
    }
    return nil
}

func writeBrightness(_ pct: Int) -> Bool {
    guard let setB = setBrightnessFn else { return false }
    let v = Float(max(0, min(100, pct))) / 100
    var ok = false
    for d in displayIDs() {
        if setB(d, v) == 0 { ok = true }
    }
    return ok
}

func defaultOutput() -> AudioDeviceID {
    var device = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device)
    return st == noErr ? device : 0
}

func propAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
}

func hasProp(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> Bool {
    var addr = propAddress(selector)
    addr.mElement = element
    return device != 0 && AudioObjectHasProperty(device, &addr)
}

func readFloat(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement) -> Float? {
    var addr = propAddress(selector)
    addr.mElement = element
    var value: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    let st = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value)
    return st == noErr ? value : nil
}

func writeFloat(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement, _ value: Float32) -> Bool {
    var addr = propAddress(selector)
    addr.mElement = element
    var v = value
    let size = UInt32(MemoryLayout<Float32>.size)
    return AudioObjectSetPropertyData(device, &addr, 0, nil, size, &v) == noErr
}

func readUInt32(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement) -> UInt32? {
    var addr = propAddress(selector)
    addr.mElement = element
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    let st = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value)
    return st == noErr ? value : nil
}

func writeUInt32(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement, _ value: UInt32) -> Bool {
    var addr = propAddress(selector)
    addr.mElement = element
    var v = value
    let size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectSetPropertyData(device, &addr, 0, nil, size, &v) == noErr
}

// 大多数设备支持主声道（element main / 0）；部分设备只暴露 1、2 声道，按常见声道回退。
func audioElements(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> [AudioObjectPropertyElement] {
    let main = kAudioObjectPropertyElementMain
    if hasProp(device, selector, main) { return [main] }
    return [1, 2].filter { hasProp(device, selector, $0) }
}

func readVolume() -> Int? {
    let d = defaultOutput()
    guard d != 0 else { return nil }
    let elems = audioElements(d, kAudioDevicePropertyVolumeScalar)
    let vals = elems.compactMap { readFloat(d, kAudioDevicePropertyVolumeScalar, $0) }
    guard !vals.isEmpty else { return nil }
    let avg = vals.reduce(0, +) / Float(vals.count)
    return Int((max(0, min(1, avg)) * 100).rounded())
}

func writeVolume(_ pct: Int) -> Bool {
    let d = defaultOutput()
    guard d != 0 else { return false }
    let elems = audioElements(d, kAudioDevicePropertyVolumeScalar)
    guard !elems.isEmpty else { return false }
    let v = Float(max(0, min(100, pct))) / 100
    var ok = true
    for e in elems { if !writeFloat(d, kAudioDevicePropertyVolumeScalar, e, v) { ok = false } }
    return ok
}

func readMuted() -> Bool? {
    let d = defaultOutput()
    guard d != 0 else { return nil }
    let elems = audioElements(d, kAudioDevicePropertyMute)
    let vals = elems.compactMap { readUInt32(d, kAudioDevicePropertyMute, $0) }
    guard !vals.isEmpty else { return nil }
    return vals.contains { $0 != 0 }
}

func writeMuted(_ on: Bool) -> Bool {
    let d = defaultOutput()
    guard d != 0 else { return false }
    let elems = audioElements(d, kAudioDevicePropertyMute)
    guard !elems.isEmpty else { return false }
    var ok = true
    for e in elems { if !writeUInt32(d, kAudioDevicePropertyMute, e, on ? 1 : 0) { ok = false } }
    return ok
}

var cachedBrightness: Int? = readBrightness()

func emit(id: Int = 0) {
    var payload: [String: Any] = ["ok": true, "id": id]
    if let v = readVolume() { payload["volume"] = v }
    if let m = readMuted() { payload["muted"] = m }
    if let b = readBrightness() ?? cachedBrightness { payload["brightness"] = b; cachedBrightness = b }
    if let d = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
       let s = String(data: d, encoding: .utf8) {
        print(s)
        fflush(stdout)
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
emit()
while let line = readLine() {
    let all = line.split(separator: " ").map { String($0) }
    guard !all.isEmpty else { continue }
    let reqId = Int(all[0]) ?? 0
    let parts = reqId != 0 ? Array(all.dropFirst()) : all
    guard let op = parts.first?.uppercased() else { continue }
    switch op {
    case "VOL":
        if parts.count >= 2, let n = Int(parts[1]) { _ = writeVolume(n) }
        emit(id: reqId)
    case "MUTE":
        if parts.count >= 2 {
            let on: Bool
            if let n = Int(parts[1]) { on = n != 0 } else { on = parts[1].lowercased() == "true" }
            _ = writeMuted(on)
        }
        emit(id: reqId)
    case "BRIGHT":
        if parts.count >= 2, let n = Int(parts[1]) {
            if writeBrightness(n) { cachedBrightness = max(0, min(100, n)) }
        }
        emit(id: reqId)
    case "GET":
        emit(id: reqId)
    case "QUIT":
        exit(0)
    default:
        emit(id: reqId)
    }
}
