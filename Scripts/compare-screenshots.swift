#!/usr/bin/env swift
// Compares the same scenes as drawn by several apps.
//
//   swift Scripts/compare-screenshots.swift OUT DIR... [--theme matched]
//
// Each DIR holds what an app's chat-screenshots script saved, named
// <theme>-<device>-<appearance>-<size>-<scene>-<surface>.png.
//
// The apps put different headers above a conversation, and an objective's chat
// opens with its instruction, so a row may sit higher in one picture than in
// another. Rows of pixels are therefore matched in order, whatever their
// height, and compared with the first surface:
//
//   unmatched  points of drawing found in only one of the two, below the first
//              row they share; anything above it is a header or scrolled away
//   shifts     places where the space between two shared rows differs. One is
//              expected: the empty space a short conversation leaves
//
// OUT gets one picture a scene: the surfaces side by side, with unmatched rows
// marked in red at their left edge.
import AppKit

/// A channel may differ by this much: glass samples what is behind it. A row
/// may also fall between two pixels in one picture and on one in the other, so
/// a pixel is compared with the range its neighbors above and below span.
let tolerance = 24

struct Picture {
    let width, height: Int
    var bytes: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        bytes = [UInt8](repeating: 255, count: width * height * 4)
    }

    init?(_ url: URL, isSplit: Bool) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        // In a split picture only the left half is the app's.
        self.init(width: isSplit ? image.width / 2 : image.width, height: image.height)
        withContext { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
    }

    mutating func withContext<T>(_ body: (CGContext) -> T) -> T {
        let width = width, height = height
        return bytes.withUnsafeMutableBytes { buffer in
            body(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!)
        }
    }

    mutating func write(to url: URL) {
        let image = withContext { $0.makeImage()! }
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    /// Rows with something on them. One color from edge to edge is the space
    /// between rows.
    func drawnRows() -> [Int] {
        bytes.withUnsafeBufferPointer { bytes in
            (0..<height).filter { y in
                let start = y * width * 4
                for index in 0..<(width * 4) where abs(Int(bytes[start + index]) - Int(bytes[start + index % 4])) > 4 {
                    return true
                }
                return false
            }
        }
    }

    /// Sums over stretches of a row: enough to tell most rows apart without
    /// comparing every pixel.
    func digest(_ y: Int) -> [Int32] {
        var sums = [Int32](repeating: 0, count: digestParts)
        let start = y * width * 4
        bytes.withUnsafeBufferPointer { bytes in
            for x in 0..<width {
                let at = start + x * 4
                sums[x * digestParts / width] += Int32(bytes[at]) + Int32(bytes[at + 1]) + Int32(bytes[at + 2])
            }
        }
        return sums
    }

    /// Whether each pixel of a row lies within what `other` has there or
    /// directly above or below.
    func row(_ y: Int, isWithin other: Picture, _ otherY: Int) -> Bool {
        let rowBytes = width * 4
        let a = y * rowBytes, b = otherY * rowBytes
        let above = max(otherY - 1, 0) * rowBytes, below = min(otherY + 1, other.height - 1) * rowBytes
        return bytes.withUnsafeBufferPointer { mine in
            other.bytes.withUnsafeBufferPointer { theirs in
                for index in 0..<rowBytes {
                    let value = Int(mine[a + index])
                    let one = Int(theirs[above + index]), two = Int(theirs[b + index]), three = Int(theirs[below + index])
                    if value < min(one, two, three) - tolerance || value > max(one, two, three) + tolerance { return false }
                }
                return true
            }
        }
    }
}

let digestParts = 24

/// The least and most of a row's sums and those of the rows beside it.
func digestRange(_ picture: Picture, _ y: Int) -> (low: [Int32], high: [Int32]) {
    var low = picture.digest(y), high = low
    for near in [max(y - 1, 0), min(y + 1, picture.height - 1)] {
        for (part, sum) in picture.digest(near).enumerated() {
            low[part] = min(low[part], sum)
            high[part] = max(high[part], sum)
        }
    }
    return (low, high)
}

/// Pairs of rows drawn the same, top to bottom: a longest common subsequence.
func pairs(_ a: Picture, _ rowsA: [Int], _ b: Picture, _ rowsB: [Int]) -> [(Int, Int)] {
    let digestsA = rowsA.map { digestRange(a, $0) }, digestsB = rowsB.map { digestRange(b, $0) }
    // A stretch may drift this far in all before its pixels are too different.
    let drift = Int32(a.width / digestParts * 9)
    let columns = rowsB.count + 1
    var same = [Bool](repeating: false, count: rowsA.count * columns)
    for i in 0..<rowsA.count {
        for j in 0..<rowsB.count {
            var mayMatch = true
            for part in 0..<digestParts where digestsA[i].low[part] > digestsB[j].high[part] + drift
                || digestsB[j].low[part] > digestsA[i].high[part] + drift {
                mayMatch = false
                break
            }
            guard mayMatch else { continue }
            same[i * columns + j] = a.row(rowsA[i], isWithin: b, rowsB[j]) || b.row(rowsB[j], isWithin: a, rowsA[i])
        }
    }
    var length = [Int32](repeating: 0, count: (rowsA.count + 1) * columns)
    for i in 0..<rowsA.count {
        for j in 0..<rowsB.count {
            let above = length[i * columns + j + 1], left = length[(i + 1) * columns + j]
            length[(i + 1) * columns + j + 1] = same[i * columns + j] ? length[i * columns + j] + 1 : max(above, left)
        }
    }
    var result: [(Int, Int)] = []
    var i = rowsA.count, j = rowsB.count
    while i > 0, j > 0 {
        if same[(i - 1) * columns + j - 1] {
            result.append((rowsA[i - 1], rowsB[j - 1]))
            i -= 1
            j -= 1
        } else if length[(i - 1) * columns + j] >= length[i * columns + j - 1] {
            i -= 1
        } else {
            j -= 1
        }
    }
    return result.reversed()
}

var arguments = Array(CommandLine.arguments.dropFirst())
var theme = "matched"
if let index = arguments.firstIndex(of: "--theme"), index + 1 < arguments.count {
    theme = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
}
guard arguments.count >= 2 else {
    print("usage: compare-screenshots.swift OUT DIR... [--theme matched]")
    exit(2)
}
let out = URL(fileURLWithPath: arguments.removeFirst())
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

// Scene → surface → file, in the order the folders were given.
var scenes: [String: [(surface: String, url: URL)]] = [:]
for directory in arguments {
    let files = try FileManager.default.contentsOfDirectory(
        at: URL(fileURLWithPath: directory), includingPropertiesForKeys: nil
    )
    for url in files.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) where url.pathExtension == "png" {
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-").map(String.init)
        guard parts.count == 6, parts[0] == theme else { continue }
        scenes[parts[0..<5].joined(separator: "-"), default: []].append((parts[5], url))
    }
}

var isDifferent = scenes.isEmpty
for (scene, surfaces) in scenes.sorted(by: { $0.key < $1.key }) {
    let isSplit = scene.contains("-ipad-")
    let scale = isSplit ? 2 : 3
    let pictures = surfaces.compactMap { Picture($0.url, isSplit: isSplit) }
    guard pictures.count == surfaces.count, pictures.count > 1, let first = pictures.first,
          pictures.allSatisfy({ $0.width == first.width && $0.height == first.height })
    else {
        print("\(scene): not comparable")
        isDifferent = true
        continue
    }

    let drawn = pictures.map { $0.drawnRows() }
    var sheet = Picture(width: first.width * pictures.count, height: first.height)
    for (index, picture) in pictures.enumerated() {
        for y in 0..<picture.height {
            let from = y * picture.width * 4
            let to = (y * sheet.width + index * picture.width) * 4
            for offset in 0..<(picture.width * 4) { sheet.bytes[to + offset] = picture.bytes[from + offset] }
        }
    }
    func mark(_ y: Int, _ index: Int) {
        for x in 0..<(4 * scale) {
            let at = (y * sheet.width + index * first.width + x) * 4
            sheet.bytes[at] = 220
            sheet.bytes[at + 1] = 0
            sheet.bytes[at + 2] = 0
        }
    }

    var results: [String] = []
    for index in 1..<pictures.count {
        let shared = pairs(first, drawn[0], pictures[index], drawn[index])
        // Every header ends above this line.
        let header = 180 * scale
        guard let start = shared.first(where: { $0.0 > header && $0.1 > header }) else {
            results.append("\(surfaces[index].surface) shares nothing")
            isDifferent = true
            continue
        }
        let below = shared.filter { $0.0 >= start.0 && $0.1 >= start.1 }
        let inFirst = Set(below.map(\.0)), inOther = Set(below.map(\.1))
        let missing = drawn[0].filter { $0 >= start.0 && !inFirst.contains($0) }
        let added = drawn[index].filter { $0 >= start.1 && !inOther.contains($0) }
        for y in missing { mark(y, 0) }
        for y in added { mark(y, index) }
        var shifts = 0
        for (one, next) in zip(below, below.dropFirst()) where abs((next.0 - one.0) - (next.1 - one.1)) > 1 { shifts += 1 }
        let unmatched = Double(missing.count + added.count) / Double(scale)
        if unmatched > 2 || shifts > 1 { isDifferent = true }
        let points = String(format: "%.1f", unmatched)
        results.append("\(surfaces[index].surface) \(below.count / scale)pt shared, \(points)pt unmatched, \(shifts) shifts")
    }
    print("\(scene): \(results.joined(separator: "; "))")
    sheet.write(to: out.appendingPathComponent(scene + ".png"))
}
exit(isDifferent ? 1 : 0)
