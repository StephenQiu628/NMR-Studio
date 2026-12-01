import SwiftUI

struct StudioTutorialPlotGuide: View {
    let step: StudioTutorial.Step
    let guide: ClosedRange<Double>
    let data: PlotState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let geometry = PlotGeometry(field: PlotGeometry.field(size: proxy.size), ordinate: data.ordinateSpan)
            let field = geometry.field
            let x1 = max(field.minX, geometry.x(guide.upperBound, in: data.window))
            let x2 = min(field.maxX, geometry.x(guide.lowerBound, in: data.window))
            let y = proxy.size.height - field.maxY
            // On the full spectrum a wider margin also exposes the 1.26 ppm triplet.
            let margin: CGFloat = step == .zoom ? 12 : 32
            let left = max(field.minX, x1 - margin)
            let right = min(field.maxX, x2 + margin)
            let accent = StudioColors(dark: colorScheme == .dark).accent
            Path { path in
                if step == .markPeak {
                    // Marking records both ppm and intensity. Indicate the two vertical limits too.
                    path.addRect(CGRect(x: x1, y: y + 4, width: max(1, x2 - x1), height: max(1, field.height - 8)))
                    return
                }
                for x in [x1, x2] {
                    path.move(to: CGPoint(x: x, y: y + 4))
                    path.addLine(to: CGPoint(x: x, y: y + field.height - 4))
                }
            }
            .stroke(accent, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            Color.clear
                .frame(width: max(1, right - left), height: field.height)
                .studioTourTarget(step.target)
                .position(x: (right + left) / 2, y: y + field.height / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct TutorialFilesView: View {
    let urls: [URL]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors = StudioColors(dark: scheme == .dark)
        VStack(alignment: .leading, spacing: 10) {
            Text("已保存的练习文件").font(.headline)
            ForEach(urls, id: \.self) { url in
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label(url.lastPathComponent, systemImage: "doc")
                        .lineLimit(1)
                }
                .help(url.path)
            }
        }
        .padding(18)
        .frame(width: 308, alignment: .leading)
        .background(colors.raised, in: RoundedRectangle(cornerRadius: 10))
    }
}
