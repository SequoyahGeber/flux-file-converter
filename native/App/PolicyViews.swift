import SwiftUI

/// Presents a screen (the Mac diagnostics log) as its own sheet with "Done".
struct DoneSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let content: Content
    var body: some View {
        NavigationStack {
            content.toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        // Settings sheets on the Mac (standard §Settings): at least 400 tall, ideally 520; the content scrolls.
        .frame(minWidth: 620, idealWidth: 620, minHeight: 400, idealHeight: 520)
        #endif
    }
}
