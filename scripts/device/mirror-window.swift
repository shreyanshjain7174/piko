// Prints "<windowID> <x> <y> <width> <height>" for the iPhone Mirroring phone window (screen points).
import CoreGraphics
import Foundation

let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
let candidates = list.compactMap { w -> (Int, CGRect)? in
    guard (w[kCGWindowOwnerName as String] as? String) == "iPhone Mirroring",
          (w[kCGWindowLayer as String] as? Int) == 0,
          let id = w[kCGWindowNumber as String] as? Int,
          let b = w[kCGWindowBounds as String] as? [String: CGFloat],
          let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"],
          width > 100, height > 100 else { return nil }
    return (id, CGRect(x: x, y: y, width: width, height: height))
}
// The phone window is taller than it is wide; take the largest one.
guard let best = candidates.filter({ $0.1.height > $0.1.width }).max(by: { $0.1.height < $1.1.height }) ?? candidates.first else {
    FileHandle.standardError.write("no iPhone Mirroring window on screen\n".data(using: .utf8)!)
    exit(1)
}
print(best.0, Int(best.1.minX), Int(best.1.minY), Int(best.1.width), Int(best.1.height))
