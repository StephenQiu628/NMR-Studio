import AppKit
import SwiftUI

@MainActor
enum NMR2DWorkspaceCheck {
    /// Exercise document ownership with a separate one-dimensional window still
    /// open, including the native SwiftUI structure sheet and its dismissal.
    static func runWindowRouting() throws {
        func insist(_ ok:Bool,_ message:String) throws { if !ok { throw NMRError("2D routing: "+message) } }
        _=NSApplication.shared;NSApp.setActivationPolicy(.regular);NSApp.finishLaunching()
        NSApp.activate(ignoringOtherApps:true)
        var commandChanges=0
        let observation=NMR2DCommandState.shared.objectWillChange.sink { commandChanges+=1 }
        defer { withExtendedLifetime(observation) {} }
        let other=NSWindow(contentRect:CGRect(x:0,y:0,width:500,height:400),styleMask:[.titled],backing:.buffered,defer:false)
        other.alphaValue=0;other.makeKeyAndOrderFront(nil)
        let controller=try NMR2DWindowController.show(spectrum:.demo(.cosy))
        controller.window.alphaValue=0;controller.window.makeKey()
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer {
            controller.store.showStructure=false
            if let sheet=controller.window.attachedSheet { controller.window.endSheet(sheet) }
            // Test cleanup must not raise an unsaved-change dialog on failure.
            try? controller.store.save(to:directory.appendingPathComponent("cleanup.nmrstudio2d"))
            controller.window.orderOut(nil);controller.window.close();other.orderOut(nil)
            try? FileManager.default.removeItem(at:directory)
        }
        func settle(_ condition:()->Bool) {
            let deadline=Date().addingTimeInterval(4)
            while !condition() && Date()<deadline {
                while let event=NSApp.nextEvent(matching:.any,until:Date().addingTimeInterval(0.01),inMode:.default,dequeue:true) {
                    NSApp.sendEvent(event)
                }
                _=RunLoop.current.run(mode:.default,before:Date().addingTimeInterval(0.02))
            }
        }
        settle { NSApp.keyWindow===controller.window }
        try insist(NMR2DWindowController.activeStore===controller.store,"active 2D document while another window remains open")
        let url=directory.appendingPathComponent("active.nmrstudio2d")
        try controller.store.save(to:url)
        let changesBeforePick=commandChanges
        controller.store.pick(x:7.2,y:7.2,toleranceX:0.15,toleranceY:0.15)
        try insist(commandChanges>changesBeforePick,"document changes notify command enablement")
        try insist(NMR2DWindowController.saveActive() && (try NMR2DProject.read(url)).peaks.count==1,"save command targets active 2D project")
        controller.store.showStructure=true
        settle { controller.window.attachedSheet != nil }
        guard let sheet=controller.window.attachedSheet else { throw NMRError("2D routing: native structure sheet did not appear") }
        sheet.makeKey()
        try insist(NMR2DWindowController.activeStore===controller.store,"structure sheet retains 2D command owner")
        controller.store.rename(controller.store.peaks[0].id,to:"关联峰")
        try insist(NMR2DWindowController.saveActive() && (try NMR2DProject.read(url)).peaks[0].label=="关联峰","save with structure sheet open stays in 2D")
        controller.store.showStructure=false
        settle { controller.window.attachedSheet == nil }
        controller.window.makeKey()
        try insist(NMR2DWindowController.activeStore===controller.store,"sheet dismissal restores 2D owner")
        NMR2DWindowController.activeStore?.undo()
        try insist(controller.store.peaks.first?.label=="P1","undo after sheet close targets 2D history")
        try controller.store.save(to:url)
        other.makeKey()
        try insist(NMR2DWindowController.activeStore==nil,"switching back to 1D clears 2D routing")
        print("PASS 2D command ownership: independent window, native structure sheet, save and undo after dismissal")
    }

    /// Native view interaction check; kept separate from the numeric default checks.
    static func runUI(spectrum: NMR2DSpectrum, output: URL, theme: String) throws {
        func insist(_ ok:Bool,_ message:String) throws { if !ok { throw NMRError("2D native UI: "+message) } }
        _=NSApplication.shared;NSApp.setActivationPolicy(.accessory);NSApp.finishLaunching()
        UserDefaults.standard.setVolatileDomain(["NMRStudio.appearance":theme],forName:UserDefaults.argumentDomain)
        let store=try NMR2DStore(spectrum:spectrum)
        let window=NSWindow(contentRect:CGRect(x:0,y:0,width:1320,height:850),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        window.appearance=NSAppearance(named:theme=="dark" ? .darkAqua:.aqua)
        let view=NSHostingView(rootView:NMR2DWorkspace(store:store,save:{_ in false},export:{_ in}).studioTheme())
        view.frame=CGRect(x:0,y:0,width:1320,height:850);view.autoresizingMask=[.width,.height]
        window.contentView=view;window.alphaValue=0;window.orderBack(nil)
        defer { window.orderOut(nil);window.contentView=nil }
        let deadline=Date().addingTimeInterval(45)
        while store.isRendering && Date()<deadline { _=RunLoop.current.run(mode:.default,before:Date().addingTimeInterval(0.03)) }
        try insist(!store.isRendering && !store.contours.isEmpty,"contour preparation")
        view.layoutSubtreeIfNeeded();window.displayIfNeeded()
        func plots(_ node:NSView)->[NMR2DPlotView] { (node as? NMR2DPlotView).map{[$0]} ?? node.subviews.flatMap(plots) }
        guard let plot=plots(view).first else { throw NMRError("Missing actual native 2D plot") }
        var best:(Int,Int,Double)?
        for row in 1..<(spectrum.height-1) {
            for col in 1..<(spectrum.width-1) {
                let v=abs(spectrum.value(x:col,y:row))
                if best==nil || v>best!.2 { best=(col,row,v) }
            }
        }
        guard let best else { throw NMRError("No peak in UI fixture") }
        let geometry=NMR2DPlotGeometry(field:plot.field,viewport:store.viewport)
        let peakPoint=geometry.point(x:spectrum.x.ppm[best.0],y:spectrum.y.ppm[best.1])
        func event(_ type:NSEvent.EventType,_ point:CGPoint)->NSEvent {
            NSEvent.mouseEvent(with:type,location:plot.convert(point,to:nil),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                              windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        }
        plot.mouseDown(with:event(.leftMouseDown,peakPoint));plot.mouseUp(with:event(.leftMouseUp,peakPoint))
        try insist(store.peaks.count==1 && abs(store.peaks[0].intensity)==best.2,"native click selects full-resolution measured maximum")
        store.tool = .zoom
        let a=CGPoint(x:plot.field.minX+plot.field.width*0.2,y:plot.field.minY+plot.field.height*0.2)
        let b=CGPoint(x:plot.field.minX+plot.field.width*0.8,y:plot.field.minY+plot.field.height*0.8)
        plot.mouseDown(with:event(.leftMouseDown,a));plot.mouseDragged(with:event(.leftMouseDragged,b));plot.mouseUp(with:event(.leftMouseUp,b))
        try insist(store.viewport != NMR2DViewport(spectrum:spectrum) && store.spectrum.values==spectrum.values,"native rectangular zoom preserves data")
        store.resetViewport();store.tool = .pick
        let renderDeadline=Date().addingTimeInterval(45)
        while store.isRendering && Date()<renderDeadline { _=RunLoop.current.run(mode:.default,before:Date().addingTimeInterval(0.03)) }
        try insist(!store.isRendering,"full-view redraw after zoom")
        let settle=Date().addingTimeInterval(0.3)
        while Date()<settle { _=RunLoop.current.run(mode:.default,before:Date().addingTimeInterval(0.01)) }
        view.layoutSubtreeIfNeeded();window.displayIfNeeded()
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        guard let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw NMRError("2D UI bitmap") }
        view.cacheDisplay(in:view.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent(theme+"-workspace.png"))
        try plot.export(to:output.appendingPathComponent(theme+"-plot.pdf"),pdf:true)
        try plot.export(to:output.appendingPathComponent(theme+"-plot.png"),pdf:false)
        try insist((try Data(contentsOf:output.appendingPathComponent(theme+"-plot.pdf"))).starts(with:Data("%PDF".utf8)),"vector PDF export")
        print("PASS native 2D UI \(theme): \(spectrum.experiment.title), \(spectrum.width)×\(spectrum.height), exact click, rectangular zoom, PNG/PDF")
    }

    static func run() throws {
        func require(_ condition: Bool,_ message:String) throws {
            if !condition { throw NMRError("2D workspace check: "+message) }
        }
        let spectrum=NMR2DSpectrum.demo(.noesy)
        let store=try NMR2DStore(spectrum:spectrum,prepareRendering:false)
        let original=spectrum.values
        store.pick(x:4.1,y:1.2,toleranceX:0.15,toleranceY:0.15)
        try require(store.peaks.count==1 && store.peaks[0].intensity<0,"signed negative cross-peak picking")
        let first=store.peaks[0]
        try require(first.xPPM==spectrum.x.ppm[first.column] && first.yPPM==spectrum.y.ppm[first.row],"exact original grid coordinate")
        store.pick(x:4.1,y:1.2,toleranceX:0.15,toleranceY:0.15)
        try require(store.peaks.count==1 && store.selectedPeakID==first.id,"repeat pick selects rather than duplicates")
        store.pick(x:7.2,y:7.2,toleranceX:0.15,toleranceY:0.15)
        try require(store.peaks.count==2 && store.peaks[1].intensity>0,"positive peak independent of negative")
        let second=store.peaks[1]
        store.rename(first.id,to:"H1, \"H2\"")
        try require(store.csv().contains("\"H1, \"\"H2\"\"\""),"CSV escapes user labels")
        store.delete(first.id)
        try require(store.peaks.count==1 && store.canUndo,"peak delete records undo")
        store.undo()
        try require(store.peaks.count==2 && store.canRedo,"undo restores peaks")
        store.redo();store.undo()

        let view=NMR2DViewport(xLow:0,xHigh:8,yLow:0,yHigh:9)
        store.setViewport(view)
        let geometry=NMR2DPlotGeometry(field:CGRect(x:50,y:60,width:800,height:600),viewport:view)
        let point=geometry.point(x:4.1,y:1.2),back=geometry.ppm(point)
        try require(abs(back.x-4.1)<1e-12 && abs(back.y-1.2)<1e-12,"ppm/pixel roundtrip")
        try require(geometry.point(x:8,y:0)==CGPoint(x:50,y:60) && geometry.point(x:0,y:9)==CGPoint(x:850,y:660),"F2 high left and F1 low top orientation")
        try require(store.spectrum.values==original,"picking/zooming do not alter measured data")

        let grid=NMR2DRenderGrid(spectrum:spectrum,limit:96)
        let segments=grid.contours(fraction:0.04)
        try require(!segments.isEmpty && segments.contains{$0.negative} && segments.contains{!$0.negative},"both contour signs retained")
        try require(grid.x.count==96 && grid.y.count==96 && grid.maximum>0,"display sampling bounded separately from original grid")
        // 192/80 is deliberately nonintegral. Enumerate the source indices that
        // actually enter each bin, independently of the inverse boundary formula.
        let uneven=NMR2DRenderGrid(spectrum:spectrum,limit:80)
        try require(uneven.x.count==80 && uneven.y.count==80,"nonintegral pooling fixture dimensions")
        for (source,display) in [(spectrum.x.ppm,uneven.x),(spectrum.y.ppm,uneven.y)] {
            for (bin,coordinate) in display.enumerated() {
                let members=source.indices.filter { min(display.count-1,$0*display.count/source.count)==bin }
                guard let first=members.first,let last=members.last else { throw NMRError("Empty nonintegral pooling bin") }
                let expected=(source[first]+source[last])/2
                try require(abs(coordinate-expected)<1e-12,"pooled ppm center matches actual contributing samples in bin \(bin)")
            }
        }
        let close=NMR2DViewport(xLow:3.8,xHigh:4.4,yLow:0.9,yHigh:1.5)
        let detailed=NMR2DRenderGrid(spectrum:spectrum,limit:96,viewport:close,globalMaximum:grid.maximum)
        try require(detailed.x.count<96 && detailed.maximum==grid.maximum && detailed.x.contains(first.xPPM),
                    "zoom regenerates native-resolution contours and preserves the global threshold scale")

        // The structure module independently checks native clipboard decoding. Here
        // validate the real cross-peak links survive the self-contained 2D archive.
        let image=NSImage(size:NSSize(width:80,height:50))
        image.lockFocus();NSColor.white.setFill();CGRect(x:0,y:0,width:80,height:50).fill();image.unlockFocus()
        var structure=StructureAssignmentDocument()
        structure.imageData=image.tiffRepresentation;structure.imageType="public.tiff"
        structure.labels=[StructureAtomLabel(id:UUID(),label:"H-2",x:0.4,y:0.5,peaks:[
            StructurePeakReference(id:second.id.uuidString,label:second.label,xPPM:second.xPPM,yPPM:second.yPPM,experiment:spectrum.experiment.title)
        ])]
        store.setStructure(structure)
        try require(store.structure.labels.count==1,"valid image and measured peak association accepted")
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let url=directory.appendingPathComponent("roundtrip.nmrstudio2d")
        try store.save(to:url)
        let reopened=try NMR2DStore(project:NMR2DProject.read(url),url:url,prepareRendering:false)
        try require(!store.dirty && !reopened.dirty && reopened.peaks==store.peaks && reopened.structure==store.structure && reopened.viewport==view && reopened.spectrum.values==original,
                    "binary project preserves peaks, image, links, viewport and the full signed matrix")
        reopened.delete(second.id)
        try require(reopened.structure.labels[0].peaks.isEmpty,"deleting a peak removes dangling structural links")
        reopened.undo()
        try require(reopened.structure.labels[0].peaks.count==1,"undo restores structural links alongside peak")
        var broken=reopened.project
        broken.peaks=[]
        var rejected=false
        do { try broken.write(url) } catch { rejected=true }
        try require(rejected && (try NMR2DProject.read(url)).peaks==store.peaks,"invalid project cannot overwrite a good save")
        print("PASS 2D workspace: signed peak picking, geometry, contours, undo, structure links and self-contained persistence")
    }
}
