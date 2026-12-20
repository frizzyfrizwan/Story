import PDFKit

/// How a page looks on screen compared with the numbers stored in the file.
///
/// A PDF page can be turned and can hide part of its sheet behind a crop.
/// "Page space" is the file's own coordinates, which annotations and text
/// positions use. "Display space" is what a reader sees: upright, cropped,
/// origin at the bottom left.
struct PageGeometry {
    let crop: CGRect
    /// 0, 90, 180 or 270, clockwise.
    let rotation: Int
    let displaySize: CGSize
    /// The page is upright and shows its whole sheet, so both spaces agree.
    let isPlain: Bool

    private let toDisplay: CGAffineTransform

    init(page: PDFPage) {
        self.init(
            crop: page.bounds(for: .cropBox),
            media: page.bounds(for: .mediaBox),
            rotation: page.rotation
        )
    }

    init(crop: CGRect, media: CGRect, rotation rawRotation: Int) {
        let rotation = ((rawRotation % 360) + 360) % 360
        self.crop = crop
        self.rotation = rotation
        isPlain = rotation == 0 && crop.origin == .zero && crop.equalTo(media)
        switch rotation {
        case 90:
            displaySize = CGSize(width: crop.height, height: crop.width)
            toDisplay = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: -crop.minY, ty: crop.maxX)
        case 180:
            displaySize = crop.size
            toDisplay = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: crop.maxX, ty: crop.maxY)
        case 270:
            displaySize = CGSize(width: crop.height, height: crop.width)
            toDisplay = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: crop.maxY, ty: -crop.minX)
        default:
            displaySize = crop.size
            toDisplay = CGAffineTransform(translationX: -crop.minX, y: -crop.minY)
        }
    }

    var displayBounds: CGRect { CGRect(origin: .zero, size: displaySize) }

    func displayRect(_ pageRect: CGRect) -> CGRect { pageRect.applying(toDisplay) }
    func pageRect(_ displayRect: CGRect) -> CGRect { displayRect.applying(toDisplay.inverted()) }
}
