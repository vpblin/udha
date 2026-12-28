import AppKit
import SwiftUI

// Runs the real text view off screen: what is shown and what would be saved must match.
@MainActor @Observable final class Model { var texts = ["a": "AAA", "b": "BBB"]; var name = "a" }
struct Host: View {
    @Bindable var model: Model
    var body: some View {
        PlainTextEditor(text: Binding(get: { model.texts[model.name]! }, set: { model.texts[model.name] = $0 })).id(model.name)
    }
}
@main @MainActor struct Check {
    static func find(_ view: NSView) -> NSTextView? { (view as? NSTextView) ?? view.subviews.lazy.compactMap(find).first }
    static func main() {
        _ = NSApplication.shared
        let model = Model()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Host(model: model))
        func settle() { window.contentView!.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
        func view() -> NSTextView { settle(); return find(window.contentView!)! }
        func same(_ expected: String, _ label: String) {
            let shown = view().string, held = model.texts[model.name]!
            if shown != expected || held != expected { print("FAIL \(label): shown \(shown), held \(held)"); exit(1) }
        }
        func type(_ text: String) {
            let v = view(); window.makeFirstResponder(v)
            v.insertText(text, replacementRange: NSRange(location: (v.string as NSString).length, length: 0)); settle()
        }
        func undo() { view().undoManager!.undo() }
        type(" --flag \"q\""); same("AAA --flag \"q\"", "typing is exact")
        undo(); same("AAA", "undo")
        view().undoManager!.redo(); same("AAA --flag \"q\"", "redo")
        model.texts["a"] = "EXT"; same("EXT", "reload")
        undo(); same("AAA --flag \"q\"", "undo of a reload")
        let first = model.texts["a"]!
        model.name = "b"; same("BBB", "switch file")
        type("y"); undo(); same("BBB", "undo in the second file")
        if view().undoManager!.canUndo { undo() }
        if model.texts["a"] != first { print("FAIL undo crossed files"); exit(1) }
        print("Rules editor checks passed.")
    }
}
