import PDFKit
import SwiftUI

/// Draw boxes over anything on a page. The boxes go on the copy only, and
/// this is free for everyone.
struct BlackoutEditor: View {
    let model: ShareReviewModel
    @State var startPage: Int

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var boxes: [CGRect] = []
    @State private var dragStart: CGPoint?
    @State private var dragNow: CGPoint?

    private var pages: [Int] { model.pageIndices }
    private var page: Int { startPage }

    private var geometry: PageGeometry? {
        model.preview?.page(at: page).map(PageGeometry.init(page:))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text("Drag over anything to cover it in the copy. Tap a box to remove it.")
                    .font(.footnote)
                    .foregroundStyle(FolioTheme.quietInk)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                canvas
                pageBar
            }
            .padding(.vertical, 10)
            .background(FolioTheme.canvas)
            .navigationTitle("Page \(page + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        model.setBoxes(boxes, on: page)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .task(id: page) { await load() }
        }
    }

    private var canvas: some View {
        GeometryReader { proxy in
            let size = geometry?.displaySize ?? CGSize(width: 612, height: 792)
            let fitted = PDFService.aspectFit(size, in: CGRect(origin: .zero, size: proxy.size))
            let scale = fitted.width / max(size.width, 1)
            ZStack(alignment: .topLeading) {
                if let image {
                    Image(uiImage: image).resizable().frame(width: fitted.width, height: fitted.height)
                } else {
                    Rectangle().fill(Color.white).frame(width: fitted.width, height: fitted.height)
                        .overlay(ProgressView())
                }
                ForEach(Array(boxes.enumerated()), id: \.offset) { index, box in
                    let shown = viewRect(box, scale: scale, height: size.height)
                    Rectangle()
                        .fill(Color.black)
                        .frame(width: shown.width, height: shown.height)
                        .offset(x: shown.minX, y: shown.minY)
                        .onTapGesture { boxes.remove(at: index) }
                        .accessibilityLabel("Box \(index + 1)")
                        .accessibilityHint("Double-tap to remove it")
                        .accessibilityAddTraits(.isButton)
                }
                if let dragStart, let dragNow {
                    let rect = CGRect(origin: dragStart, size: .zero).union(CGRect(origin: dragNow, size: .zero))
                    Rectangle()
                        .fill(Color.black.opacity(0.6))
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
            .frame(width: fitted.width, height: fitted.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        dragStart = value.startLocation
                        dragNow = value.location
                    }
                    .onEnded { value in
                        let rect = CGRect(origin: value.startLocation, size: .zero).union(CGRect(origin: value.location, size: .zero))
                            .intersection(CGRect(origin: .zero, size: fitted.size))
                        dragStart = nil
                        dragNow = nil
                        guard rect.width > 3, rect.height > 3, let geometry else { return }
                        // The view's top-left points, back to the page's own space.
                        let display = CGRect(
                            x: rect.minX / scale, y: size.height - rect.maxY / scale,
                            width: rect.width / scale, height: rect.height / scale
                        )
                        boxes.append(geometry.pageRect(display))
                        Haptics.tap()
                    }
            )
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Page \(page + 1)")
        }
        .padding(.horizontal, 16)
    }

    private var pageBar: some View {
        HStack(spacing: 16) {
            Button {
                move(by: -1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(pages.first == page)
            .accessibilityLabel("Previous page")
            Button("Cover the whole page") {
                if let geometry { boxes = [geometry.crop] }
            }
            .buttonStyle(.bordered)
            Button {
                move(by: 1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(pages.last == page)
            .accessibilityLabel("Next page")
        }
        .padding(.bottom, 6)
    }

    private func viewRect(_ box: CGRect, scale: CGFloat, height: CGFloat) -> CGRect {
        guard let geometry else { return .zero }
        let shown = geometry.displayRect(box)
        return CGRect(x: shown.minX * scale, y: (height - shown.maxY) * scale, width: shown.width * scale, height: shown.height * scale)
    }

    private func move(by step: Int) {
        guard let position = pages.firstIndex(of: page), pages.indices.contains(position + step) else { return }
        model.setBoxes(boxes, on: page)
        startPage = pages[position + step]
    }

    private func load() async {
        boxes = model.boxes(on: page)
        image = nil
        guard let pdfPage = model.preview?.page(at: page) else { return }
        image = await Task.detached(priority: .userInitiated) {
            PDFService.render(page: pdfPage, scale: 2)
        }.value
    }
}
