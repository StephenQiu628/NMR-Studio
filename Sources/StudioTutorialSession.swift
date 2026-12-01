import SwiftUI

/// Keep the live document and its editor mounted while the user measures the demo.
@MainActor
final class StudioTutorialSession: ObservableObject {
    @MainActor struct Practice {
        let workbench = Workbench(waitingForPracticeFile: true)
        let tutorial: StudioTutorial

        init(outputDirectory: URL?) {
            tutorial = StudioTutorial(outputDirectory: outputDirectory)
        }
    }

    @Published private(set) var practice: Practice?

    private let outputDirectory: URL?

    init(outputDirectory: URL? = nil) { self.outputDirectory = outputDirectory }

    func start() {
        guard practice == nil else { return }
        practice = Practice(outputDirectory: outputDirectory)
    }

    func end() {
        practice = nil
    }
}
