// Runs Vision text recognition on a screenshot and prints visible text with centre and box in phone points.
// Usage: mirror-elements --image PATH [--width W --height H] [--json]
import CoreGraphics
import Foundation
import ImageIO
import Vision

struct Box: Encodable {
    let x: Int
    let y: Int
    let w: Int
    let h: Int
}

struct Element: Encodable {
    let text: String
    let x: Int
    let y: Int
    let box: Box
}

func die(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write("\(message)\n".data(using: .utf8)!)
    exit(code)
}

var imagePath: String?
var widthArg: Double?
var heightArg: Double?
var jsonOutput = false

let args = Array(CommandLine.arguments.dropFirst())
var i = 0
while i < args.count {
    switch args[i] {
    case "--image":
        i += 1
        guard i < args.count else { die("missing value for --image", code: 2) }
        imagePath = args[i]
    case "--width":
        i += 1
        guard i < args.count, let v = Double(args[i]), v > 0 else { die("invalid value for --width", code: 2) }
        widthArg = v
    case "--height":
        i += 1
        guard i < args.count, let v = Double(args[i]), v > 0 else { die("invalid value for --height", code: 2) }
        heightArg = v
    case "--json":
        jsonOutput = true
    default:
        die("usage: mirror-elements --image PATH [--width W --height H] [--json]", code: 2)
    }
    i += 1
}

guard let path = imagePath else {
    die("usage: mirror-elements --image PATH [--width W --height H] [--json]", code: 2)
}

let url = URL(fileURLWithPath: path)
guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
      let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    die("failed to load image: \(path)")
}

let width = widthArg ?? (Double(cgImage.width) / 2.0)
let height = heightArg ?? (Double(cgImage.height) / 2.0)

func runOCR(cgImage: CGImage) throws -> [VNRecognizedTextObservation] {
    let request = VNRecognizeTextRequest()
    // Revision 2 + CPU avoids an E5RT/ANE compilation failure (CRImageReaderError 1) on macOS 27 beta.
    request.revision = VNRecognizeTextRequestRevision2
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.usesCPUOnly = true

    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    try handler.perform([request])
    return request.results ?? []
}

let observations: [VNRecognizedTextObservation]
do {
    observations = try runOCR(cgImage: cgImage)
} catch {
    do {
        observations = try runOCR(cgImage: cgImage)
    } catch {
        die("Vision recognition failed: \(error.localizedDescription)")
    }
}
var raw: [Element] = observations.compactMap { obs in
    guard let candidate = obs.topCandidates(1).first else { return nil }
    let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }

    let b = obs.boundingBox
    let bx = b.minX * width
    let by = (1.0 - b.minY - b.height) * height
    let bw = b.width * width
    let bh = b.height * height
    let cx = bx + bw / 2.0
    let cy = by + bh / 2.0

    return Element(
        text: text,
        x: Int(cx.rounded()),
        y: Int(cy.rounded()),
        box: Box(
            x: Int(bx.rounded()),
            y: Int(by.rounded()),
            w: Int(bw.rounded()),
            h: Int(bh.rounded())
        )
    )
}

// Sort top-to-bottom, grouping items on the same visual row (within 6 pt vertically) left-to-right.
raw.sort { a, b in
    if a.y != b.y { return a.y < b.y }
    if a.x != b.x { return a.x < b.x }
    return a.text < b.text
}

var sorted: [Element] = []
var row: [Element] = []
var rowAnchorY: Int?
for el in raw {
    if let anchor = rowAnchorY, abs(el.y - anchor) <= 6 {
        row.append(el)
    } else {
        if !row.isEmpty {
            row.sort { a, b in
                if a.x != b.x { return a.x < b.x }
                if a.y != b.y { return a.y < b.y }
                return a.text < b.text
            }
            sorted.append(contentsOf: row)
        }
        row = [el]
        rowAnchorY = el.y
    }
}
if !row.isEmpty {
    row.sort { a, b in
        if a.x != b.x { return a.x < b.x }
        if a.y != b.y { return a.y < b.y }
        return a.text < b.text
    }
    sorted.append(contentsOf: row)
}

if jsonOutput {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
        let data = try encoder.encode(sorted)
        if let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    } catch {
        die("JSON encoding failed: \(error.localizedDescription)")
    }
} else {
    for el in sorted {
        let cleanText = el.text.replacingOccurrences(of: "\n", with: " ")
        print("(\(el.x), \(el.y)) [\(el.box.x), \(el.box.y), \(el.box.w)x\(el.box.h)] \(cleanText)")
    }
}
