import SwiftUI

/// Grid columns that follow the horizontal size class instead of assuming a
/// phone-width screen. Compact (every existing iPhone, and the Duo's outer
/// display) keeps the original column count, so nothing changes there; regular
/// (the Duo's inner display, iPad-style widths) gets more columns rather than
/// two stretched ones. Reads the size class, not the idiom or orientation —
/// Apple's guidance for the Duo.
enum AdaptiveColumns {
    static func grid(compact: Int = 2, regular: Int = 3, spacing: CGFloat, sizeClass: UserInterfaceSizeClass?) -> [GridItem] {
        let count = sizeClass == .regular ? regular : compact
        return Array(repeating: GridItem(.flexible(), spacing: spacing), count: count)
    }
}

/// Cards in one column on a phone, two equal-height columns on a regular-width
/// screen. `Grid` (not `LazyVGrid`) so every card in a row gets the row's
/// height — cards fill it with `.frame(maxHeight: .infinity, alignment: .top)`
/// before their background, and a short card no longer floats mid-row.
struct CardGrid<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    var spacing: CGFloat = 12
    @ViewBuilder var cell: (Item) -> Cell

    @Environment(\.horizontalSizeClass) private var sizeClass

    private struct Row: Identifiable { let id: Int; let items: [Item] }
    private var rows: [Row] {
        stride(from: 0, to: items.count, by: 2).map { Row(id: $0, items: Array(items[$0..<min($0 + 2, items.count)])) }
    }

    var body: some View {
        if sizeClass == .regular {
            Grid(alignment: .topLeading, horizontalSpacing: spacing, verticalSpacing: spacing) {
                ForEach(rows) { row in
                    GridRow {
                        ForEach(row.items) { cell($0) }
                        if row.items.count == 1 { Color.clear.gridCellUnsizedAxes(.vertical) }
                    }
                }
            }
        } else {
            VStack(spacing: spacing) { ForEach(items) { cell($0) } }
        }
    }
}
