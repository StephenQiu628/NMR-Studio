import SwiftUI
import AppKit

enum StudioTourTarget: Hashable {
    case openPractice, referenceTool, solventSelection, referencePlot, referenceApply
    case zoomPlot, integralTool, integralPlot, boundaryEditor, referenceSettings, hydrogenForm
    case peakTool, peakPlot, reviewButton, assignmentForm, fullSpectrum
    case reportTool, textConfirmation, saveTool, exportTool, result
}

private struct StudioTourAnchors: PreferenceKey {
    static var defaultValue: [StudioTourTarget: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [StudioTourTarget: Anchor<CGRect>],
                       nextValue: () -> [StudioTourTarget: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, last in last })
    }
}

extension View {
    func studioTourTarget(_ target: StudioTourTarget?) -> some View {
        anchorPreference(key: StudioTourAnchors.self, value: .bounds) { anchor in
            target.map { [$0: anchor] } ?? [:]
        }
    }

    func studioTourOverlay(target: StudioTourTarget?, step: Int, total: Int,
                           chapter: StudioTutorial.Chapter = .calibrate,
                           canJumpChapters: Bool = false,
                           title: String, instruction: String, finish: Bool,
                           onSkip: (() -> Void)? = nil,
                           onJumpChapter: ((StudioTutorial.Chapter) -> Void)? = nil,
                           onExit: @escaping () -> Void) -> some View {
        overlayPreferenceValue(StudioTourAnchors.self) { anchors in
            if let target {
                GeometryReader { geometry in
                    let canvas = CGRect(origin: .zero, size: geometry.size)
                    let focus = anchors[target].map { geometry[$0].intersection(canvas) } ?? .null
                    StudioTourSpotlight(canvas: canvas, focus: focus, step: step, total: total,
                                        chapter: chapter, canJumpChapters: canJumpChapters,
                                        title: title, instruction: instruction, finish: finish,
                                        onSkip: onSkip, onJumpChapter: onJumpChapter, onExit: onExit)
                }
            }
        }
    }
}

// Each shield covers only its part of the backdrop. There is no view at all in
// the opening, so the native plot and text fields keep their usual event stream.
private struct StudioTourShield: NSViewRepresentable {
    final class Shield: NSView {
        override func mouseDown(with event: NSEvent) {}
        override func rightMouseDown(with event: NSEvent) {}
        override func otherMouseDown(with event: NSEvent) {}
        override func scrollWheel(with event: NSEvent) {}
    }

    func makeNSView(context: Context) -> Shield {
        let view = Shield(frame: .zero)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: Shield, context: Context) {}
}

private struct StudioTourSpotlight: View {
    let canvas: CGRect
    let focus: CGRect
    let step, total: Int
    let chapter: StudioTutorial.Chapter
    let canJumpChapters: Bool
    let title, instruction: String
    let finish: Bool
    let onSkip: (() -> Void)?
    let onJumpChapter: ((StudioTutorial.Chapter) -> Void)?
    let onExit: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var colors: StudioColors { StudioColors(dark: colorScheme == .dark) }

    private var shieldRects: [CGRect] {
        guard !focus.isEmpty else { return [canvas] }
        return [
            CGRect(x: 0, y: 0, width: canvas.width, height: focus.minY),
            CGRect(x: 0, y: focus.maxY, width: canvas.width, height: canvas.height - focus.maxY),
            CGRect(x: 0, y: focus.minY, width: focus.minX, height: focus.height),
            CGRect(x: focus.maxX, y: focus.minY, width: canvas.width - focus.maxX, height: focus.height)
        ].filter { !$0.isEmpty }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(canvas)
                if !focus.isEmpty {
                    path.addRoundedRect(in: focus, cornerSize: CGSize(width: 8, height: 8))
                }
            }
            .fill(.black.opacity(colorScheme == .dark ? 0.62 : 0.50), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            if !focus.isEmpty {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(colors.accent, lineWidth: 2)
                    .frame(width: focus.width, height: focus.height)
                    .position(x: focus.midX, y: focus.midY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            let rects = shieldRects
            ForEach(rects.indices, id: \.self) { index in
                let rect = rects[index]
                StudioTourShield()
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .accessibilityHidden(true)
            }

            StudioTourCalloutLayout(focus: focus) {
                callout
            }
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
        .onAppear(perform: announceStep)
        .onChange(of: step) { _ in announceStep() }
    }

    private var callout: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 4-chapter progress selector
            HStack(spacing: 4) {
                ForEach(StudioTutorial.Chapter.allCases) { item in
                    let isCurrent = item == chapter
                    Button {
                        onJumpChapter?(item)
                    } label: {
                        Text(item.title)
                            .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(isCurrent ? colors.selection : colors.panel.opacity(0.6), in: Capsule())
                            .foregroundStyle(isCurrent ? colors.accent : colors.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canJumpChapters || isCurrent || onJumpChapter == nil)
                }
            }

            Text(title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(colors.text)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("tutorial.step.title")
            Text(instruction)
                .font(.system(size: 15))
                .foregroundStyle(colors.text)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text("第 \(step)/\(total) 步")
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(colors.secondary)
                Spacer()
                if !finish, let onSkip {
                    Button("跳过此步", action: onSkip)
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .accessibilityIdentifier("tutorial.skip")
                }
                Button(finish ? "完成教学" : "退出教学", action: onExit)
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.regular)
                    .accessibilityIdentifier("tutorial.exit")
            }
        }
        .padding(15)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(colors.raised)
                .shadow(color: .black.opacity(0.30), radius: 10, y: 4)
                .onTapGesture { } // A click on the card must not reach the spectrum.
        }
    }

    private func announceStep() {
        guard let window = NSApp.keyWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: "第 \(step) 步，\(title)。\(instruction)",
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

// Place the measured card beside a narrow control or above a wide plot. If a
// full-window plot leaves too little margin, cover the blank upper-left first.
private struct StudioTourCalloutLayout: Layout {
    let focus: CGRect
    private let margin: CGFloat = 12
    private let gap: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                       cache: inout ()) {
        guard let card = subviews.first else { return }
        let visible = CGRect(origin: .zero, size: bounds.size).insetBy(dx: margin, dy: margin)
        let width = max(1, min(324, visible.width))
        let cardProposal = ProposedViewSize(width: width, height: nil)
        let size = card.sizeThatFits(cardProposal)
        func clamp(_ value: CGFloat, from low: CGFloat, through high: CGFloat) -> CGFloat {
            max(low, min(value, high))
        }
        var origin = visible.origin
        if !focus.isEmpty {
            let x = clamp(focus.midX - size.width / 2, from: visible.minX,
                          through: visible.maxX - size.width)
            let y = clamp(focus.midY - size.height / 2, from: visible.minY,
                          through: visible.maxY - size.height)
            let placements = [
                CGPoint(x: focus.maxX + gap, y: y),
                CGPoint(x: focus.minX - size.width - gap, y: y),
                CGPoint(x: x, y: focus.maxY + gap),
                CGPoint(x: x, y: focus.minY - size.height - gap)
            ]
            // For a toolbar button, users naturally read the tip directly below it.
            let ordered = focus.height < 100 ? [placements[2], placements[3], placements[0], placements[1]] : placements
            origin = ordered.first { visible.contains(CGRect(origin: $0, size: size)) } ?? visible.origin
        }
        card.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                   anchor: .topLeading, proposal: cardProposal)
    }
}
