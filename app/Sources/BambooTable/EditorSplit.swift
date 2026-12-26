import SwiftUI

/// An editor above its results, which take the rest of the height. The line between them can be dragged.
///
/// Not a `VSplitView`, which is only as wide as what it holds and shares the height as it likes.
struct EditorSplit<Editor: View, Results: View>: View {
    @ViewBuilder var editor: Editor
    @ViewBuilder var results: Results
    /// The same in every tab, and kept.
    @AppStorage("editorHeight") private var height = 220.0
    @State private var dragged: Double?

    private static var least: Double { 120 }
    private static var line: Double { 13 }

    var body: some View {
        GeometryReader { space in
            let most = max(Self.least, space.size.height - Self.least - Self.line)
            let shown = min(max(height, Self.least), most)
            VStack(spacing: 0) {
                editor.frame(maxWidth: .infinity).frame(height: shown)
                BambooRule()
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.line)
                    .contentShape(.rect)
                    .pointerStyle(.rowResize)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            let start = dragged ?? shown
                            dragged = start
                            height = min(max(start + drag.translation.height, Self.least), most)
                        }
                        .onEnded { _ in dragged = nil })
                    .accessibilityHidden(true)
                results.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
