// Posts scroll-wheel events at a screen point: mirror-scroll X Y DY [steps]. Positive DY scrolls content up (reveals below).
import CoreGraphics
import Foundation

let a = CommandLine.arguments
guard a.count >= 4, let x = Double(a[1]), let y = Double(a[2]), let dy = Int32(a[3]) else {
    FileHandle.standardError.write("usage: mirror-scroll X Y DY [steps]\n".data(using: .utf8)!); exit(2)
}
let steps = a.count > 4 ? max(1, Int(a[4]) ?? 10) : 10
let point = CGPoint(x: x, y: y)
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
usleep(50_000)
for _ in 0..<steps {
    let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -dy / Int32(steps), wheel2: 0, wheel3: 0)
    e?.location = point
    e?.post(tap: .cghidEventTap)
    usleep(16_000)
}
