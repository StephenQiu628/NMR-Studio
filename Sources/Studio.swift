import SwiftUI
import AppKit

@MainActor
private struct StudioWindowContext {
    let workbench: Workbench
    let session: StudioTutorialSession
}

private struct StudioWindowContextKey: FocusedValueKey {
    typealias Value = StudioWindowContext
}

private extension FocusedValues {
    var studioContext: StudioWindowContext? {
        get { self[StudioWindowContextKey.self] }
        set { self[StudioWindowContextKey.self] = newValue }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    private let workbenches = NSHashTable<Workbench>.weakObjects()

    func register(_ workbench: Workbench) {
        workbenches.add(workbench)
    }

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard NMR2DWindowController.mayTerminate() else { return .terminateCancel }
        guard sender.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return .terminateNow }
        for workbench in workbenches.allObjects {
            if !workbench.mayReplace() { return .terminateCancel }
        }
        return .terminateNow
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
private struct StudioWindowRoot: View {
    let delegate: Delegate
    @StateObject private var w = Workbench()
    @StateObject private var tutorialSession = StudioTutorialSession()

    var body: some View {
        StudioView(w: w, session: tutorialSession)
            .background(WindowMonitor(w: w))
            .onAppear { delegate.register(w) }
            .focusedSceneValue(\.studioContext, StudioWindowContext(workbench: w, session: tutorialSession))
    }
}

@MainActor
private struct StudioCommands: Commands {
    @FocusedValue(\.studioContext) private var context
    @ObservedObject private var twoDCommands=NMR2DCommandState.shared

    private var active2D: NMR2DStore? { NMR2DWindowController.activeStore }
    private var activeWorkbench: Workbench? { active2D == nil ? context?.workbench : nil }
    private var isTeaching: Bool { context?.session.practice != nil }

    private var activeTextUndoManager: UndoManager? {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return nil }
        return editor.undoManager
    }

    private func performUndo() {
        if let textUndo = activeTextUndoManager, textUndo.canUndo {
            textUndo.undo()
            return
        }
        if let store = active2D { store.undo(); return }
        guard let w = activeWorkbench, !isTeaching, !w.busy, !w.hasDraft, w.journal.canUndo else { return }
        w.undo()
    }

    private func performRedo() {
        if let textUndo = activeTextUndoManager, textUndo.canRedo {
            textUndo.redo()
            return
        }
        if let store = active2D { store.redo(); return }
        guard let w = activeWorkbench, !isTeaching, !w.busy, !w.hasDraft, w.journal.canRedo else { return }
        w.redo()
    }

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("撤销") { performUndo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled((activeTextUndoManager?.canUndo != true) && (active2D?.canUndo != true) && (activeWorkbench == nil || isTeaching || activeWorkbench!.busy || activeWorkbench!.hasDraft || !activeWorkbench!.journal.canUndo))
            Button("重做") { performRedo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled((activeTextUndoManager?.canRedo != true) && (active2D?.canRedo != true) && (activeWorkbench == nil || isTeaching || activeWorkbench!.busy || activeWorkbench!.hasDraft || !activeWorkbench!.journal.canRedo))
            Divider()
            Button("操作记录…") { activeWorkbench?.showHistory = true }
                .disabled(activeWorkbench == nil || isTeaching)
        }
        CommandGroup(after: .newItem) {
            Divider()
            Button("打开谱图…") {
                if active2D != nil { NMR2DWindowController.openPanel() } else { activeWorkbench?.openPanel() }
            }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(active2D == nil && (activeWorkbench == nil || isTeaching || activeWorkbench!.busy))
            Button("添加对比谱图（叠谱）…") { activeWorkbench?.openOverlayPanel() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(activeWorkbench == nil || isTeaching || activeWorkbench!.busy)
            Button("打开模拟氢谱") { activeWorkbench?.requestLoad(nil) }
                .disabled(activeWorkbench == nil || isTeaching || activeWorkbench!.busy)
        }
        CommandGroup(replacing: .saveItem) {
            Button("保存工程") {
                if active2D != nil { _ = NMR2DWindowController.saveActive() } else { _ = activeWorkbench?.save() }
            }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(active2D == nil && (activeWorkbench == nil || isTeaching || activeWorkbench!.busy || activeWorkbench!.hasDraft))
            Button("工程另存为…") {
                if active2D != nil { _ = NMR2DWindowController.saveActive(asNew: true) } else { _ = activeWorkbench?.save(asNew: true) }
            }
                .keyboardShortcut("s", modifiers: [.shift, .command])
                .disabled(active2D == nil && (activeWorkbench == nil || isTeaching || activeWorkbench!.busy || activeWorkbench!.hasDraft))
        }
        CommandMenu("分析") {
            Button("打开二维谱…") { NMR2DWindowController.openPanel() }
            Divider()
            Button("结构式关联归属…") {
                if let store = active2D { store.showStructure = true } else { activeWorkbench?.showStructureAssignments = true }
            }
            .disabled(active2D == nil && (activeWorkbench == nil || isTeaching || activeWorkbench!.busy || activeWorkbench!.hasDraft))
            Button("DEPT / APT 碳型辅助…") { activeWorkbench?.showCarbonEditing = true }
                .disabled(activeWorkbench == nil || isTeaching || activeWorkbench!.busy || activeWorkbench!.hasDraft || (activeWorkbench!.dataset.nucleus != .carbon13 && !activeWorkbench!.dataset.preservesEditedSigns))
        }
        CommandMenu("视图") {
            Button("放大垂直强度") { activeWorkbench?.adjustViewGain(by: 1.25) }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(activeWorkbench == nil || isTeaching)
            Button("缩小垂直强度") { activeWorkbench?.adjustViewGain(by: 0.8) }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(activeWorkbench == nil || isTeaching)
            Button("重置垂直强度（×1）") { activeWorkbench?.resetViewGain() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(activeWorkbench == nil || isTeaching || activeWorkbench?.viewGain == 1)
            Divider()
            Button("深度设置（调相 / 基线 / 展宽）…") { activeWorkbench?.showAdvancedProcessing = true }
                .keyboardShortcut(",", modifiers: [.command, .option])
                .disabled(activeWorkbench == nil || isTeaching || activeWorkbench!.busy)
            Button("叠谱对比管理…") { activeWorkbench?.showStackPanel.toggle() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(activeWorkbench == nil || isTeaching)
        }
    }
}

@main struct NMRStudio: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate

    var body: some Scene {
        WindowGroup("NMR Studio", id: "spectrum") {
            StudioWindowRoot(delegate: delegate)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            StudioCommands()
        }
    }
}
