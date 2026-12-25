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

let shots: [Shot] = [
    Shot(name: "1-fill", title: say("Fill the blanks\nin your form", "填好表格里的空白处"), note: nil, panels: [
        Panel(file: "store-1-before", crop: isPad ? area(0.02, 0.16, 0.9, 0.42) : area(0.07, 0.245, 0.77, 0.275), tag: say("Before", "填写前")),
        Panel(file: "store-1-after", crop: isPad ? area(0.02, 0.16, 0.9, 0.42) : area(0.07, 0.245, 0.77, 0.275), tag: say("After", "填写后")),
    ]),
    Shot(name: "2-sign", title: say("Sign on the right line", "签在正确的位置"),
         note: say("The landlord’s line is left for the landlord.", "房东的签名处留给房东本人。"), panels: [Panel(file: "store-2-sign")]),
    Shot(name: "3-check", title: say("Check before you share", "发送前先检查"),
         note: say("Blacking out numbers for you is part of Folio Pro.\nDrawing your own boxes is free.", "自动遮盖号码属于 Folio Pro 功能，自己画框遮盖免费。"), panels: [
        Panel(file: "store-3-check", crop: area(0, 0.07, 1, 0.45)),
        Panel(file: "store-3-copy", crop: area(0, 0.07, 1, 0.45)),
    ]),
    Shot(name: "4-paper", title: say("Start with a paper form", "纸质表格也能填"), note: nil, panels: [
        Panel(file: "store-4-paper", crop: area(0, 0.2, 1, 0.4), tag: say("Your scan", "扫描的纸质表格")),
        Panel(file: "store-4-suggestions", crop: area(0, 0.2, 1, 0.4), tag: say("Folio’s suggestions", "Folio 的填写建议")),
    ]),
    Shot(name: "5-copy", title: say("Save a finished copy", "保存完成的副本"),
         note: say("Your original file isn’t changed.", "原文件不会改变。"), panels: [Panel(file: "store-5-copy")]),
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

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for shot in shots {
    // No alpha channel: App Store Connect refuses one.
    let context = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.interpolationQuality = .high
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    context.setFillColor(paper.cgColor)
    context.fill(CGRect(origin: .zero, size: canvas))

    var top = draw(words(shot.title, size: (isPad ? 84 : 108) * unit, weight: .bold, color: ink), top: 110 * unit, width: canvas.width - 100 * unit)
    if let note = shot.note {
        top = draw(words(note, size: (isPad ? 32 : 42) * unit, weight: .regular, color: quiet), top: top + 24 * unit, width: canvas.width - 140 * unit)
    }
    top += (isPad ? 50 : 70) * unit

    let bottom = 70 * unit, gap = (isPad ? 40 : 54) * unit, side = 70 * unit
    let room = (canvas.height - top - bottom - gap * CGFloat(shot.panels.count - 1)) / CGFloat(shot.panels.count)
    for panel in shot.panels {
        let file = source.appendingPathComponent(panel.file + ".png")
        guard let image = NSImage(contentsOf: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { fatalError("Missing \(file.path)") }
        let full = CGSize(width: image.width, height: image.height)
        let cut = image.cropping(to: CGRect(x: panel.crop.minX * full.width, y: panel.crop.minY * full.height,
                                            width: panel.crop.width * full.width, height: panel.crop.height * full.height).integral)!
        let tagHeight = panel.tag == nil ? 0 : 66 * unit
        let scale = min((canvas.width - side * 2) / CGFloat(cut.width), (room - tagHeight) / CGFloat(cut.height))
        let size = CGSize(width: CGFloat(cut.width) * scale, height: CGFloat(cut.height) * scale)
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
        top += room + gap
    }

    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("\(shot.name).png"))
}
print("\(shots.count) images, \(Int(canvas.width)) x \(Int(canvas.height)), in \(output.path)")
