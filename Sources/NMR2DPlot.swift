import AppKit
import SwiftUI

struct NMR2DViewport: Codable, Equatable {
    var xLow: Double, xHigh: Double, yLow: Double, yHigh: Double
    init(spectrum: NMR2DSpectrum) {
        xLow = spectrum.x.range.lowerBound; xHigh = spectrum.x.range.upperBound
        yLow = spectrum.y.range.lowerBound; yHigh = spectrum.y.range.upperBound
    }
    init(xLow: Double, xHigh: Double, yLow: Double, yHigh: Double) {
        self.xLow = xLow; self.xHigh = xHigh; self.yLow = yLow; self.yHigh = yHigh
    }
    func validate(in spectrum: NMR2DSpectrum) throws {
        guard [xLow,xHigh,yLow,yHigh].allSatisfy(\.isFinite), xLow < xHigh, yLow < yHigh,
              spectrum.x.range.contains(xLow), spectrum.x.range.contains(xHigh),
              spectrum.y.range.contains(yLow), spectrum.y.range.contains(yHigh) else {
            throw NMRError("二维谱视窗超出数据范围。")
        }
    }
}

struct NMR2DPlotGeometry {
    let field: CGRect
    let viewport: NMR2DViewport
    // AppKit view is flipped: low F1 is at the top; high F1 at the bottom.
    func point(x: Double, y: Double) -> CGPoint {
        CGPoint(x: field.minX + (viewport.xHigh - x) / (viewport.xHigh - viewport.xLow) * field.width,
                y: field.minY + (y - viewport.yLow) / (viewport.yHigh - viewport.yLow) * field.height)
    }
    func ppm(_ point: CGPoint) -> (x: Double, y: Double) {
        (viewport.xHigh - (point.x - field.minX) / field.width * (viewport.xHigh - viewport.xLow),
         viewport.yLow + (point.y - field.minY) / field.height * (viewport.yHigh - viewport.yLow))
    }
}

struct NMR2DContourSegment {
    let x1: Double, y1: Double, x2: Double, y2: Double
    let negative: Bool
}

/// Display-only max pooling preserves narrow signals; picking always uses full resolution.
struct NMR2DRenderGrid {
    let x: [Double], y: [Double], positive: [Double], negative: [Double]
    let projectionX: [Double], projectionY: [Double]
    let maximum: Double
    let viewport: NMR2DViewport
    init(spectrum: NMR2DSpectrum, limit: Int = 420, viewport: NMR2DViewport? = nil, globalMaximum: Double? = nil) {
        let view = viewport ?? NMR2DViewport(spectrum:spectrum)
        self.viewport = view
        func bounds(_ axis:[Double],_ low:Double,_ high:Double)->(Int,Int) {
            let lo=max(0,(axis.firstIndex{$0<=high} ?? 0)-1)
            let hi=min(axis.count-1,(axis.lastIndex{$0>=low} ?? axis.count-1)+1)
            return (lo,max(lo+1,hi))
        }
        let (x0,x1)=bounds(spectrum.x.ppm,view.xLow,view.xHigh)
        let (y0,y1)=bounds(spectrum.y.ppm,view.yLow,view.yHigh)
        let width=x1-x0+1,height=y1-y0+1
        let nx = min(max(2, limit), width), ny = min(max(2, limit), height)
        var pos = [Double](repeating: 0, count: nx * ny), neg = pos
        var px = [Double](repeating: 0, count: nx), py = [Double](repeating: 0, count: ny)
        let maximum = globalMaximum ?? spectrum.maxAbs
        for row in y0...y1 {
            let gy = min(ny - 1, (row-y0) * ny / height)
            for col in x0...x1 {
                let gx = min(nx - 1, (col-x0) * nx / width), k = gy * nx + gx
                let value = spectrum.value(x: col, y: row), magnitude = abs(value)
                if value > pos[k] { pos[k] = value }
                if -value > neg[k] { neg[k] = -value }
                px[gx] = max(px[gx], magnitude); py[gy] = max(py[gy], magnitude)
            }
        }
        x = (0..<nx).map { i in
            let lo = x0+(i * width + nx - 1) / nx, hi = min(x1,x0+((i + 1) * width + nx - 1) / nx - 1)
            return (spectrum.x.ppm[lo] + spectrum.x.ppm[hi]) / 2
        }
        y = (0..<ny).map { i in
            let lo = y0+(i * height + ny - 1) / ny, hi = min(y1,y0+((i + 1) * height + ny - 1) / ny - 1)
            return (spectrum.y.ppm[lo] + spectrum.y.ppm[hi]) / 2
        }
        positive = pos; negative = neg; projectionX = px; projectionY = py; self.maximum = maximum
    }

    func contours(fraction: Double) -> [NMR2DContourSegment] {
        guard maximum > 0 else { return [] }
        var segments: [NMR2DContourSegment] = []
        let base = maximum * max(0.0001, min(0.8, fraction))
        for sign in [false, true] {
            let values = sign ? negative : positive
            let signStart = segments.count
            levelLoop: for level in 0..<9 {
                let threshold = base * pow(1.65, Double(level))
                if threshold > maximum { break }
                for row in 0..<(y.count - 1) {
                    if Task.isCancelled { return [] }
                    for col in 0..<(x.count - 1) {
                        let a = values[row * x.count + col], b = values[row * x.count + col + 1]
                        let c = values[(row + 1) * x.count + col + 1], d = values[(row + 1) * x.count + col]
                        let v = [a,b,c,d], points = [(x[col],y[row]),(x[col+1],y[row]),(x[col+1],y[row+1]),(x[col],y[row+1])]
                        var hits = [(edge: Int, x: Double, y: Double)]()
                        for edge in 0..<4 {
                            let next = (edge + 1) % 4
                            if (v[edge] >= threshold) != (v[next] >= threshold) {
                                let f = (threshold - v[edge]) / (v[next] - v[edge])
                                hits.append((edge, points[edge].0 + f * (points[next].0 - points[edge].0),
                                             points[edge].1 + f * (points[next].1 - points[edge].1)))
                            }
                        }
                        func add(_ i: Int, _ j: Int) {
                            segments.append(NMR2DContourSegment(x1: hits[i].x,y1: hits[i].y,x2: hits[j].x,y2: hits[j].y,negative: sign))
                        }
                        if hits.count == 2 { add(0,1) }
                        else if hits.count == 4 {
                            // Bilinear asymptotic decider for ambiguous saddle cells.
                            let determinant = (a-threshold)*(c-threshold) - (b-threshold)*(d-threshold)
                            if determinant >= 0 { add(0,1); add(2,3) }
                            else { add(0,3); add(1,2) }
                        }
                        // Bound pathological noisy images without blocking UI or exporting huge paths.
                        if segments.count - signStart >= 300_000 { break levelLoop }
                    }
                }
            }
        }
        return segments
    }
}

enum NMR2DTool: String, CaseIterable { case pick = "选交叉峰", zoom = "框选缩放" }

struct NMR2DPlot: NSViewRepresentable {
    @ObservedObject var store: NMR2DStore
    let dark: Bool
    func makeNSView(context: Context) -> NMR2DPlotView { NMR2DPlotView() }
    func updateNSView(_ view: NMR2DPlotView, context: Context) {
        view.store = store; view.dark = dark; view.needsDisplay = true
    }
}

final class NMR2DPlotView: NSView {
    weak var store: NMR2DStore?
    var dark = false
    private var anchor: CGPoint?
    private var cursor: CGPoint?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var field: CGRect { CGRect(x: 72, y: 66, width: max(20,bounds.width - 102), height: max(20,bounds.height - 126)) }
    private var foreground: NSColor { dark ? .init(calibratedWhite: 0.92, alpha: 1) : .init(calibratedWhite: 0.16, alpha: 1) }
    private var positive: NSColor { dark ? NSColor(calibratedRed: 0.25, green: 0.85, blue: 0.84, alpha: 1) : NSColor(calibratedRed: 0, green: 0.47, blue: 0.51, alpha: 1) }
    private let negative = NSColor(calibratedRed: 0.89, green: 0.34, blue: 0.47, alpha: 1)

    private func text(_ value: String, at point: CGPoint, size: CGFloat = 12, color: NSColor? = nil) {
        (value as NSString).draw(at: point, withAttributes: [.font:NSFont.systemFont(ofSize:size),.foregroundColor:color ?? foreground])
    }
    override func draw(_ dirtyRect: NSRect) {
        (dark ? NSColor(calibratedRed:0.067,green:0.114,blue:0.149,alpha:1) : .white).setFill()
        bounds.fill()
        guard let store else { return }
        let geometry = NMR2DPlotGeometry(field: field,viewport:store.viewport)
        let framePath = NSBezierPath(rect:field); framePath.lineWidth = 0.7
        foreground.withAlphaComponent(0.35).setStroke(); framePath.stroke()
        for i in 0...5 {
            let f = Double(i)/5
            let x = store.viewport.xHigh - f * (store.viewport.xHigh - store.viewport.xLow)
            let y = store.viewport.yLow + f * (store.viewport.yHigh - store.viewport.yLow)
            let point = geometry.point(x:x,y:y)
            text(String(format:"%.2f",x),at:CGPoint(x:point.x-17,y:field.maxY+9))
            text(String(format:"%.2f",y),at:CGPoint(x:8,y:point.y-7))
            let tick = NSBezierPath(); tick.move(to:CGPoint(x:point.x,y:field.maxY)); tick.line(to:CGPoint(x:point.x,y:field.maxY+4))
            tick.move(to:CGPoint(x:field.minX-4,y:point.y)); tick.line(to:CGPoint(x:field.minX,y:point.y)); tick.stroke()
        }
        text("\(store.spectrum.x.label) / ppm",at:CGPoint(x:field.midX-60,y:bounds.maxY-24),size:14)
        text(store.spectrum.y.label+" / ppm",at:CGPoint(x:5,y:field.minY-25),size:13)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect:field).addClip()
        for isNegative in [false,true] where isNegative ? store.showNegative : store.showPositive {
            let path = NSBezierPath(); path.lineWidth = 0.8
            for segment in store.contours where segment.negative == isNegative {
                path.move(to:geometry.point(x:segment.x1,y:segment.y1)); path.line(to:geometry.point(x:segment.x2,y:segment.y2))
            }
            (isNegative ? negative : positive).setStroke(); path.stroke()
        }
        for peak in store.peaks {
            let point = geometry.point(x:peak.xPPM,y:peak.yPPM)
            let selected = peak.id == store.selectedPeakID
            let mark = NSBezierPath(ovalIn:CGRect(x:point.x-5,y:point.y-5,width:10,height:10))
            mark.lineWidth = selected ? 2.5 : 1.0
            (selected ? NSColor.systemOrange : foreground).setStroke(); mark.stroke()
            text(peak.label,at:CGPoint(x:point.x+7,y:point.y-12),size:13)
            if selected {
                let hair = NSBezierPath(); hair.setLineDash([4,4],count:2,phase:0)
                hair.move(to:CGPoint(x:field.minX,y:point.y));hair.line(to:CGPoint(x:field.maxX,y:point.y))
                hair.move(to:CGPoint(x:point.x,y:field.minY));hair.line(to:CGPoint(x:point.x,y:field.maxY))
                NSColor.systemOrange.withAlphaComponent(0.4).setStroke();hair.stroke()
            }
        }
        if let anchor, let cursor, store.tool == .zoom {
            let r = CGRect(x:min(anchor.x,cursor.x),y:min(anchor.y,cursor.y),width:abs(anchor.x-cursor.x),height:abs(anchor.y-cursor.y)).intersection(field)
            NSColor.systemTeal.withAlphaComponent(0.12).setFill();r.fill()
            NSColor.systemTeal.setStroke();NSBezierPath(rect:r).stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
        if let grid = store.grid, grid.maximum > 0 {
            let path = NSBezierPath()
            var started = false
            for (i,x) in grid.x.enumerated() where x >= store.viewport.xLow && x <= store.viewport.xHigh {
                let p = CGPoint(x:geometry.point(x:x,y:store.viewport.yLow).x,y:field.minY-9-38*grid.projectionX[i]/grid.maximum)
                if started { path.line(to:p) } else { path.move(to:p);started=true }
            }
            positive.setStroke();path.lineWidth=1;path.stroke()
            let vertical = NSBezierPath();started=false
            for (i,y) in grid.y.enumerated() where y >= store.viewport.yLow && y <= store.viewport.yHigh {
                let p=CGPoint(x:field.maxX+5+20*grid.projectionY[i]/grid.maximum,y:geometry.point(x:store.viewport.xLow,y:y).y)
                if started { vertical.line(to:p) } else { vertical.move(to:p);started=true }
            }
            vertical.stroke()
            text("|强度| 最大值投影",at:CGPoint(x:field.minX,y:5),size:11,color:foreground.withAlphaComponent(0.65))
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard let store else { return }
        let point=convert(event.locationInWindow,from:nil)
        guard field.contains(point) else { return }
        if event.clickCount == 2 { store.resetViewport();return }
        anchor=point;cursor=point;window?.makeFirstResponder(self)
    }
    override func mouseDragged(with event: NSEvent) {
        guard anchor != nil else { return };cursor=convert(event.locationInWindow,from:nil);needsDisplay=true
    }
    override func mouseUp(with event: NSEvent) {
        guard let store,let start=anchor else { return }
        defer { anchor=nil;cursor=nil;needsDisplay=true }
        let end=convert(event.locationInWindow,from:nil), geometry=NMR2DPlotGeometry(field:field,viewport:store.viewport)
        if store.tool == .zoom && abs(end.x-start.x)>5 && abs(end.y-start.y)>5 {
            let rectangle=CGRect(x:min(start.x,end.x),y:min(start.y,end.y),width:abs(start.x-end.x),height:abs(start.y-end.y)).intersection(field)
            let a=geometry.ppm(CGPoint(x:rectangle.minX,y:rectangle.minY)),b=geometry.ppm(CGPoint(x:rectangle.maxX,y:rectangle.maxY))
            store.setViewport(NMR2DViewport(xLow:b.x,xHigh:a.x,yLow:a.y,yHigh:b.y))
        } else if store.tool == .pick && field.contains(end) {
            let ppm=geometry.ppm(end)
            let dx=(store.viewport.xHigh-store.viewport.xLow)*10/field.width
            let dy=(store.viewport.yHigh-store.viewport.yLow)*10/field.height
            store.pick(x:ppm.x,y:ppm.y,toleranceX:dx,toleranceY:dy)
        }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { anchor=nil;cursor=nil;needsDisplay=true;return }
        super.keyDown(with:event)
    }
    func export(to url: URL, pdf: Bool) throws {
        guard store != nil else { throw NMRError("尚无二维谱。") }
        let old=dark;dark=false;defer { dark=old;needsDisplay=true }
        needsDisplay=true;displayIfNeeded()
        if pdf { try dataWithPDF(inside:bounds).write(to:url,options:.atomic) }
        else {
            guard let bitmap=bitmapImageRepForCachingDisplay(in:bounds) else { throw NMRError("无法创建二维谱图像。") }
            cacheDisplay(in:bounds,to:bitmap)
            guard let png=bitmap.representation(using:.png,properties:[:]) else { throw NMRError("无法编码二维谱图像。") }
            try png.write(to:url,options:.atomic)
        }
    }
}
