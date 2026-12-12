import AppKit
import SwiftUI

enum SetupDiagnostics {
    static func build(_ value: String) -> String {
        guard !value.isEmpty, value.count <= 32,
              value.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) else {
            return "unknown"
        }
        return value
    }
}

struct DiagnosticsButton: View {
    let model: OnboardingModel
    @State private var didCopy = false

    var body: some View {
        Button(didCopy ? "Copied" : "Copy Diagnostics") {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            didCopy = pasteboard.setString(model.diagnostics, forType: .string)
        }
        .help("Copies setup status and version numbers without your websites or browsing activity.")
        .task(id: didCopy) {
            guard didCopy else { return }
            try? await Task.sleep(for: .seconds(3))
            didCopy = false
        }
    }
}
