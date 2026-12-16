// The dashboard's live picture, the way VNC does it: after the first picture, only the parts of the screen that changed
// are sent, as small JPEGs. The dashboard runs `Mac Ctrl --stream 1280` while someone is looking, so it has this app's
// permission. Pictures go to stdout. On stdin come the page's answer to each one ("a 12"), where the pointer is ("p 0.5 0.5")
// and whether nobody is touching anything ("c 1"). The answers show how good the line is: on a slow one the pictures get
// smaller and rougher and the parts near the pointer go first, so they are never late. Once things are still, it gets sharp.
import AppKit
import ImageIO
import ScreenCaptureKit

final class ScreenStream: NSObject, SCStreamOutput, SCStreamDelegate {
    private static let tile = 64, rate: Int32 = 30, still = 0.25, calmGap = 0.5  // seconds
    private let width: Int
    let queue = DispatchQueue(label: "stream", qos: .userInteractive)
    private var stream: SCStream?
    private var latest: CVPixelBuffer?               // still to be compared with what the page shows
    private var newest: CVPixelBuffer?               // the same, but kept: going back to an older one would show the past
    private var shown = [UInt8](), w = 0, h = 0      // what the page shows now
    private var rough = [Int: Double]()              // tiles it has only in quick quality, and since when
    private var number: UInt32 = 0, flying: [(number: UInt32, bytes: Int, at: Double)] = []  // sent, not answered yet
    private var pointer = CGPoint(x: 0.5, y: 0.5), calm = false, last = 0.0, later = false, polishing = false
    private var cost = (quick: 1500.0, sharp: 3000.0, half: 600.0)  // bytes a tile takes, learned on the way
    // How much may be on its way at once. It grows while answers come quickly and shrinks when they get late.
    private(set) var room = 60_000.0
    private var best = (now: 10.0, before: 10.0, since: 0.0), shrunk = 0.0  // the quickest answers lately
    private var quality: (quick: Double, sharp: Double, half: Bool) { room >= 60_000 ? (0.5, 0.82, false) : room >= 25_000 ? (0.38, 0.75, false) : (0.3, 0.62, true) }

    init(width: Int) { self.width = width }

    static func run(_ args: [String]) -> Never {
        _ = NSApplication.shared
        let s = ScreenStream(width: min(max(Int(args.first ?? "") ?? 1280, 320), 2560))
        signal(SIGPIPE, SIG_DFL)  // nobody is listening any more
        Task { do { try await s.start() } catch { fail(error.localizedDescription) } }
        Thread.detachNewThread {
            while let line = readLine() {
                s.queue.async { s.hear(line) }
            }
            exit(0)  // the dashboard closed the line
        }
        dispatchMain()
    }
    private static func fail(_ why: String) -> Never { FileHandle.standardError.write(Data((why + "\n").utf8)); exit(1) }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Self.fail((error as? SCStreamError)?.code == .userStopped ? "stopped here" : error.localizedDescription)  // Stop in the menu bar
    }

    private func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { Self.fail("No screen") }
        let c = SCStreamConfiguration()
        c.width = width
        c.height = Int((Double(width) * Double(display.height) / Double(display.width)).rounded())
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.sRGB
        c.showsCursor = false  // the page draws it itself, without waiting
        c.minimumFrameInterval = CMTime(value: 1, timescale: Self.rate)
        c.queueDepth = 5
        let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let picture = CMSampleBufferGetImageBuffer(b) else { return }  // nothing new
        take(picture)
    }
    func take(_ picture: CVPixelBuffer) { latest = picture; newest = picture; send() }

    func hear(_ line: String) {
        let p = line.split(separator: " ")
        switch p.first {
        case "a": if p.count == 2, let n = UInt32(p[1]) { answered(n) }
        case "p": if p.count == 3, let x = Double(p[1]), let y = Double(p[2]) { pointer = CGPoint(x: x, y: y) }
        case "c": calm = p.last == "1"; if !calm { later = false; send() }
        default: break
        }
    }
    private func answered(_ n: UInt32) {
        let now = CACurrentMediaTime()
        if let f = flying.last(where: { $0.number <= n }) {
            let took = now - f.at
            if now - best.since > 10 { best = (took, best.now, now) }
            best.now = min(best.now, took)
            let late = took - min(best.now, best.before)
            if late > 0.2 {
                if now - shrunk > 0.3 { room = max(room * (late > 0.6 ? 0.4 : 0.65), 8_000); shrunk = now }
            } else if late < 0.1 { room = min(room * 1.06 + 1_500, 120_000) }
        }
        flying.removeAll { $0.number <= n }
        send()
    }

    /// Sends what differs from what the page shows, as much as the line can take. The rest, and newer pictures, wait their turn.
    private func send() {
        let now = CACurrentMediaTime(), busy = flying.reduce(0) { $0 + $1.bytes }
        guard let buffer = latest, flying.isEmpty || flying.count < 4 && Double(busy) < room else { return }
        let gap = calm ? Self.calmGap : 0.9 / Double(Self.rate)  // calm: saving battery, a few pictures a second are enough
        if now - last < gap {
            if !later { later = true; queue.asyncAfter(deadline: .now() + gap - (now - last)) { self.later = false; self.send() } }
            return
        }
        latest = nil
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let row = CVPixelBufferGetBytesPerRow(buffer), T = Self.tile
        if CVPixelBufferGetWidth(buffer) != w || CVPixelBufferGetHeight(buffer) != h {
            w = CVPixelBufferGetWidth(buffer); h = CVPixelBufferGetHeight(buffer)
            shown = [UInt8](repeating: 0, count: w * h * 4); rough = [:]
        }
        let across = (w + T - 1) / T, down = (h + T - 1) / T, W = w
        var tiles: [Int] = []
        shown.withUnsafeBytes { old in
            var changed = [Bool](repeating: false, count: across)
            for ty in 0..<down {
                for y in ty * T..<min((ty + 1) * T, h) where memcmp(base + y * row, old.baseAddress! + y * W * 4, W * 4) != 0 {
                    for tx in 0..<across where !changed[tx] {
                        let at = tx * T * 4
                        changed[tx] = memcmp(base + y * row + at, old.baseAddress! + y * W * 4 + at, min(T, W - tx * T) * 4) != 0
                    }
                }
                for tx in 0..<across where changed[tx] { tiles.append(ty * across + tx); changed[tx] = false }
            }
        }
        let px = Int(pointer.x * Double(w)) / T, py = Int(pointer.y * Double(h)) / T
        func near(_ list: [Int]) -> [Int] { list.sorted { max(abs($0 % across - px), abs($0 / across - py)) < max(abs($1 % across - px), abs($1 / across - py)) } }
        let space = max(room - Double(busy), 4_000)
        // A few changed tiles, like typed text, are cheap enough to be sharp right away. So are ones that became still.
        var good = tiles.count <= 12 && Double(tiles.count) * cost.sharp < space
        let half = !good && (quality.half || Double(tiles.count) * cost.quick > space)  // all of it a bit soft is better than only a part
        var most = Int(space / (good ? cost.sharp : half ? cost.half : cost.quick))
        if tiles.isEmpty {
            tiles = rough.filter { now - $0.value > Self.still }.map(\.key)
            good = true; most = Int(space / cost.sharp)
        }
        if tiles.count > max(most, 4) { tiles = Array(near(tiles).prefix(max(most, 4))); latest = buffer }  // the rest comes with the next one
        if !tiles.isEmpty {
            var go = [Bool](repeating: false, count: across * down)
            shown.withUnsafeMutableBytes { old in
                for t in tiles {
                    go[t] = true
                    if good { rough[t] = nil } else { rough[t] = now }
                    let x = t % across * T, y = t / across * T
                    for l in y..<min(y + T, h) { memcpy(old.baseAddress! + (l * W + x) * 4, base + l * row + x * 4, min(T, W - x) * 4) }
                }
            }
            let q = quality
            let bytes = write(Self.areas(go, across, down).map { CGRect(x: $0.x * T, y: $0.y * T, width: min($0.w * T, w - $0.x * T), height: min($0.h * T, h - $0.y * T)) },
                              from: base, row, good ? q.sharp : q.quick, half: half && !good)
            let each = Double(bytes) / Double(tiles.count)
            if good { cost.sharp = cost.sharp * 0.7 + each * 0.3 } else if half { cost.half = cost.half * 0.7 + each * 0.3 } else { cost.quick = cost.quick * 0.7 + each * 0.3 }
            last = now
        }
        if !rough.isEmpty && !polishing {  // look again soon whether they became still
            polishing = true
            queue.asyncAfter(deadline: .now() + Self.still + 0.02) {
                self.polishing = false
                self.latest = self.newest
                self.send()
            }
        }
    }

    /// Joins changed tiles into as few rectangles as is simple: runs in a row, then equal runs below each other.
    static func areas(_ changed: [Bool], _ across: Int, _ down: Int) -> [(x: Int, y: Int, w: Int, h: Int)] {
        var out: [(x: Int, y: Int, w: Int, h: Int)] = []
        for y in 0..<down {
            var x = 0
            while x < across {
                guard changed[y * across + x] else { x += 1; continue }
                var end = x
                while end < across && changed[y * across + end] { end += 1 }
                if let i = out.firstIndex(where: { $0.x == x && $0.w == end - x && $0.y + $0.h == y }) { out[i].h += 1 } else { out.append((x, y, end - x, 1)) }
                x = end
            }
        }
        return out
    }

    /// length, number, width, height, count, then for each part: x, y, width, height, length and its JPEG. Big-endian.
    private func write(_ areas: [CGRect], from base: UnsafeMutableRawPointer, _ row: Int, _ quality: Double, half: Bool) -> Int {
        var parts = [Data](repeating: Data(), count: areas.count)
        parts.withUnsafeMutableBufferPointer { p in
            let out = p
            DispatchQueue.concurrentPerform(iterations: areas.count) { i in out[i] = Self.jpeg(areas[i], base, row, quality, half) }
        }
        func u16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).bigEndian) { Data($0) } }
        func u32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).bigEndian) { Data($0) } }
        number += 1
        var body = u32(Int(number)) + u16(w) + u16(h) + u16(areas.count)
        for (a, p) in zip(areas, parts) { body += u16(Int(a.minX)) + u16(Int(a.minY)) + u16(Int(a.width)) + u16(Int(a.height)) + u32(p.count) + p }
        flying.append((number, body.count, CACurrentMediaTime()))
        let all = u32(body.count) + body
        all.withUnsafeBytes { b in
            var at = 0
            while at < b.count {
                let n = Darwin.write(1, b.baseAddress! + at, b.count - at)
                if n <= 0 { exit(0) }
                at += n
            }
        }
        return body.count
    }
    private static func jpeg(_ r: CGRect, _ base: UnsafeMutableRawPointer, _ row: Int, _ quality: Double, _ half: Bool) -> Data {
        let start = base + Int(r.minY) * row + Int(r.minX) * 4, out = NSMutableData()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let data = CGDataProvider(dataInfo: nil, data: start, size: (Int(r.height) - 1) * row + Int(r.width) * 4, releaseData: { _, _, _ in }),
              var image = CGImage(width: Int(r.width), height: Int(r.height), bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: info, provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let to = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return Data() }
        // Half the size each way: a quarter of the data. The page stretches it.
        if half, let c = CGContext(data: nil, width: max(image.width / 2, 1), height: max(image.height / 2, 1), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) {
            c.interpolationQuality = .low
            c.draw(image, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
            if let small = c.makeImage() { image = small }
        }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(to)
        return out as Data
    }
}
