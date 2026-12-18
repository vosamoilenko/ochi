import AnnotationTools
import AnnotationUI
import AppKit
import SwiftUI

/// The editor, whole: the picture, the chrome that floats over it, the line of prose underneath,
/// and the keyboard.
///
/// A host puts this in a window and is done. Everything that differs between hosts arrived in the
/// model's `HostProfile`, so there is nothing to configure here and nothing to reimplement.
public struct AnnotationEditorView: View {
    @Bindable var model: CanvasModel
    /// Whether the status line is drawn. A window with its own footer leaves it out.
    var showsStatusBar: Bool

    /// The keyboard tap. Shortcuts belong to the editor, not to whichever card was clicked last —
    /// a monitor keeps ⌫, ⌘Z and the tool keys working after focus has wandered into the chrome.
    @State private var monitor: Any?

    public init(model: CanvasModel, showsStatusBar: Bool = true) {
        self.model = model
        self.showsStatusBar = showsStatusBar
    }

    public var body: some View {
        VStack(spacing: 0) {
            AnnotateWorkspace(model: model)
            if showsStatusBar { StatusBar(model: model) }
        }
        .background(model.isOverlay ? Color.clear : Token.Palette.slateSink)
        .onAppear {
            // The saved document and the remembered settings, before the first frame is drawn —
            // and only the first time this editor is shown.
            model.restoreOnce()
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let typing = event.window?.firstResponder is NSText
                return model.handle(KeyStroke(event), isTyping: typing) ? nil : event
            }
        }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// The one line of prose in the editor: what just happened, and what is on the picture now.
struct StatusBar: View {
    @Bindable var model: CanvasModel

    var body: some View {
        HStack(spacing: 10) {
            Text(model.status)
                .font(Token.Typo.detail)
                .foregroundStyle(Token.Palette.ashMid)
                .lineLimit(1)
            Spacer(minLength: 8)
            meta("\(model.items.count) item\(model.items.count == 1 ? "" : "s")")
            if !model.selection.isEmpty {
                meta("\(model.selection.count) selected")
            }
            meta(model.activeDescriptor.name)
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Token.Palette.graphiteRise)
        .overlay(alignment: .top) {
            Rectangle().fill(Token.Palette.hairline).frame(height: 1)
        }
    }

    private func meta(_ text: String) -> some View {
        Text(text)
            .font(Token.Typo.meta)
            .foregroundStyle(Token.Palette.fogLow)
    }
}
