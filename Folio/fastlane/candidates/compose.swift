// Puts a caption over real captures of the app, for the App Store images.
//
//   swift fastlane/candidates/compose.swift <captures> <out> en|zh iPhone|iPad [dark]
//
// <captures> holds what StoreImageTests attached: store-1-before.png and so
// on. Nothing is drawn into a capture. Panels are cut out of it and scaled.
import AppKit

let arguments = CommandLine.arguments
guard arguments.count >= 5 else { fatalError("compose.swift <captures> <out> en|zh iPhone|iPad [dark]") }
let source = URL(fileURLWithPath: arguments[1]), output = URL(fileURLWithPath: arguments[2])
let isChinese = arguments[3] == "zh", isPad = arguments[4] == "iPad", isDark = arguments.last == "dark"
let canvas = isPad ? CGSize(width: 2064, height: 2752) : CGSize(width: 1320, height: 2868)

/// Part of a capture, in fractions of its width and height from the top left.
struct Panel {
    var file: String
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// Another capture of the same page. The crop moves up or down until it
    /// starts at the same line there.
    var likeIn: String?
    var tag: String?
}
struct Shot {
    var name: String
    var title: String
    var note: String?
    var panels: [Panel]
}
func say(_ english: String, _ chinese: String) -> String { isChinese ? chinese : english }
func area(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: x, y: y, width: width, height: height) }

// Where the interesting part of each capture is: large enough to read in
// search results, and never through the middle of a sentence.
let page = isPad ? area(0.084, 0.342, 0.797, 0.415) : area(0.08, 0.338, 0.805, 0.27)

let shots: [Shot] = [
    Shot(name: "1-fill", title: say("Fill the blanks\nin your form", "填好表格里的空白处"), note: nil, panels: [
        Panel(file: "store-1-before", crop: page, tag: say("Before", "填写前")),
        Panel(file: "store-1-after", crop: page, likeIn: "store-1-before", tag: say("After", "填写后")),
    ]),
    Shot(name: "2-sign", title: say("Sign on\nthe right line", "签在正确的位置"),
         note: say("The landlord’s line is left for the landlord.", "房东的签名处留给房东本人。"), panels: [
        Panel(file: "store-2-sign", crop: isPad ? area(0.272, 0.362, 0.446, 0.228) : area(0.11, 0.25, 0.76, 0.25)),
        Panel(file: "store-2-sign", crop: isPad ? area(0.222, 0.632, 0.556, 0.104) : area(0, 0.785, 1, 0.165)),
    ]),
    Shot(name: "3-check", title: say("Check before\nyou share", "发送前先检查"),
         note: say("Folio Pro blacks these out for you.\nDrawing your own boxes is free.", "Folio Pro 可自动遮盖这些号码，自己画框遮盖免费。"), panels: [
        Panel(file: "store-3-check", crop: isPad ? area(0.222, 0.327, 0.556, isChinese ? 0.172 : 0.215) : area(0, 0.17, 1, isChinese ? 0.285 : 0.345), tag: say("What Folio found", "Folio 找到的内容")),
        Panel(file: "store-3-copy", crop: isPad ? area(0.24, 0.372, 0.52, 0.238) : area(0.07, 0.375, 0.85, 0.265), tag: say("The copy you send", "你发送的副本")),
    ]),
    Shot(name: "4-paper", title: say("Start with\na paper form", "纸质表格也能填"), note: nil, panels: [
        Panel(file: "store-4-paper", crop: isPad ? area(0.03, 0.17, 0.94, 0.51) : area(0.03, 0.215, 0.94, isChinese ? 0.36 : 0.378), tag: say("Your scan", "扫描的纸质表格")),
        Panel(file: "store-4-suggestions", crop: isPad ? area(0.236, 0.45, 0.528, 0.141) : area(0.1, 0.318, 0.77, isChinese ? 0.24 : 0.25), tag: say("Folio’s suggestions", "Folio 的填写建议")),
    ]),
    Shot(name: "5-copy", title: say("Save a\nfinished copy", "保存完成的副本"),
         note: say("Your original isn’t changed.", "原文件不会改变。"), panels: [
        Panel(file: "store-5-copy", crop: isPad ? area(0.222, 0.642, 0.556, 0.056) : area(0, 0.812, 1, 0.082)),
        Panel(file: "store-5-reopened", crop: isPad ? area(0.25, 0.224, 0.61, 0.391) : area(0.08, 0.27, 0.82, 0.325),
              tag: say("The saved copy, opened in another app", "用另一个 App 打开保存的副本")),
    ]),
]

let paper = isDark ? NSColor(white: 0.09, alpha: 1) : NSColor(red: 0.945, green: 0.945, blue: 0.96, alpha: 1)
let ink = isDark ? NSColor.white : NSColor(white: 0.08, alpha: 1)
let quiet = isDark ? NSColor(white: 0.72, alpha: 1) : NSColor(white: 0.36, alpha: 1)
let edge = isDark ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.12)
let unit = canvas.width / 1320

func words(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, centered: Bool = true) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.alignment = centered ? .center : .left
    style.lineHeightMultiple = 1.02
    return NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style])
}

func draw(_ text: NSAttributedString, top: CGFloat, width: CGFloat) -> CGFloat {
    let height = text.boundingRect(with: CGSize(width: width, height: 4000), options: [.usesLineFragmentOrigin]).height.rounded(.up)
    text.draw(with: CGRect(x: (canvas.width - width) / 2, y: canvas.height - top - height, width: width, height: height), options: [.usesLineFragmentOrigin])
    return top + height
}

func capture(_ name: String) -> CGImage {
    let file = source.appendingPathComponent(name + ".png")
    guard let image = NSImage(contentsOf: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { fatalError("Missing \(file.path)") }
    return image
}

func cut(_ image: CGImage, _ crop: CGRect) -> CGImage {
    let full = CGSize(width: image.width, height: image.height)
    return image.cropping(to: CGRect(x: crop.minX * full.width, y: crop.minY * full.height,
                                     width: crop.width * full.width, height: crop.height * full.height).integral)!
}

/// How dark each row of an image is, from the top.
func rows(_ image: CGImage) -> [Int] {
    let width = 48
    var bytes = [UInt8](repeating: 255, count: width * image.height)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: width, height: image.height, bitsPerComponent: 8, bytesPerRow: width,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
    }
    return (0..<image.height).map { row in bytes[row * width..<(row + 1) * width].reduce(0) { $0 + 255 - Int($1) } }
}

/// The summary bar above the page can close once every blank is filled, and
/// the page then stands higher than it did before.
func aligned(_ crop: CGRect, in image: CGImage, with other: CGImage) -> CGRect {
    let part = CGRect(x: crop.minX, y: 0, width: crop.width, height: 1)
    let mine = rows(cut(image, part)), theirs = rows(cut(other, part))
    let start = Int(crop.minY * CGFloat(theirs.count)), length = Int(crop.height * 0.3 * CGFloat(theirs.count))
    let shift = (-start / 3...20).min { a, b in
        func difference(_ shift: Int) -> Int { (0..<length).reduce(0) { $0 + abs(mine[start + shift + $1] - theirs[start + $1]) } }
        return difference(a) < difference(b)
    } ?? 0
    return crop.offsetBy(dx: 0, dy: CGFloat(shift) / CGFloat(mine.count))
}

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for shot in shots {
    // No alpha channel: App Store Connect refuses one.
    let context = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.interpolationQuality = .high
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    context.setFillColor(paper.cgColor)
    context.fill(CGRect(origin: .zero, size: canvas))

    var top = draw(words(isPad ? shot.title.replacingOccurrences(of: "\n", with: " ") : shot.title, size: (isPad ? 88 : isChinese ? 128 : 150) * unit, weight: .bold, color: ink), top: 110 * unit, width: canvas.width - 100 * unit)
    if let note = shot.note {
        top = draw(words(note, size: (isPad ? 32 : 42) * unit, weight: .regular, color: quiet), top: top + 24 * unit, width: canvas.width - 140 * unit)
    }
    top += (isPad ? 50 : 70) * unit

    let side = 70 * unit, gap = (isPad ? 40 : 54) * unit
    let cuts = shot.panels.map { panel in
        let image = capture(panel.file)
        return cut(image, panel.likeIn.map { aligned(panel.crop, in: image, with: capture($0)) } ?? panel.crop)
    }
    let tags = shot.panels.map { $0.tag == nil ? 0 : 66 * unit }
    let room = canvas.height - top - 70 * unit - gap * CGFloat(cuts.count - 1) - tags.reduce(0, +)
    // As wide as the canvas allows, or less when the height runs out.
    let tall = cuts.map { CGFloat($0.height) / CGFloat($0.width) }.reduce(0, +)
    let width = min(canvas.width - side * 2, room / tall)
    top += max(0, room - width * tall) * 0.4
    for (panel, (cut, tagHeight)) in zip(shot.panels, zip(cuts, tags)) {
        let size = CGSize(width: width, height: width * CGFloat(cut.height) / CGFloat(cut.width))
        if let tag = panel.tag {
            words(tag, size: 44 * unit, weight: .semibold, color: quiet, centered: false)
                .draw(at: CGPoint(x: (canvas.width - size.width) / 2 + 8 * unit, y: canvas.height - top - 58 * unit))
        }
        let rect = CGRect(x: (canvas.width - size.width) / 2, y: canvas.height - top - tagHeight - size.height, width: size.width, height: size.height)
        let shape = CGPath(roundedRect: rect, cornerWidth: 44 * unit, cornerHeight: 44 * unit, transform: nil)
        context.saveGState()
        context.addPath(shape)
        context.clip()
        context.draw(cut, in: rect)
        context.restoreGState()
        context.addPath(shape)
        context.setStrokeColor(edge.cgColor)
        context.setLineWidth(3 * unit)
        context.strokePath()
        top += tagHeight + size.height + gap
    }

    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("\(shot.name).png"))
}
print("\(shots.count) images, \(Int(canvas.width)) x \(Int(canvas.height)), in \(output.path)")
