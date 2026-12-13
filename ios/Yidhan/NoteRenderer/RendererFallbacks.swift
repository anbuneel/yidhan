import SwiftUI
import YidhanCore

// Stand-ins until milestone 166-4 renders marks, links and lists. They keep every word on
// screen and never crash; they do not try to look finished. 166-4 replaces both.

/// Marks and links show as their plain text: no bold, no italic, no link colour, and
/// nothing to tap. 166-4 replaces this with styled text built from the same `InlineRun`s
/// (each run carries its marks).
enum PlainInlineFallback {
    static func text(for runs: [InlineRun]) -> Text {
        Text(verbatim: runs.map(\.text).joined())
    }
}

/// Bullet, ordered and task lists show each item's blocks as plain blocks: no bullet, no
/// number, no checkbox. Nested lists nest the same way. 166-4 replaces this.
struct ListFallbackView: View {
    let list: NoteBlock

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(itemBlocks.indices, id: \.self) { index in
                NoteBlocksView(blocks: itemBlocks[index])
            }
        }
    }

    private var itemBlocks: [[NoteBlock]] {
        switch list {
        case .bulletList(let list), .orderedList(let list): list.items.map(\.blocks)
        case .taskList(let list): list.items.map(\.blocks)
        default: []
        }
    }
}
