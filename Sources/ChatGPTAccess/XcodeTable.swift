/// Xcode's native Markdown tables expose their cells by row and their
/// column titles separately, as sort buttons after the last row.
enum XcodeTable {
    static func normalize(_ scroll: Node) -> Node? {
        guard scroll.role == "AXScrollArea",
              let outline = scroll.children.first(where: { $0.role == "AXOutline" }) else { return nil }

        var rows = [Node]()
        for row in outline.children where row.role == "AXRow" && row.subrole == "AXOutlineRow" {
            let cells = row.children.filter { $0.role == "AXCell" }
            if !cells.isEmpty { rows.append(Node(id: row.id, role: "AXRow", children: cells)) }
        }
        guard !rows.isEmpty else { return nil }

        // Keep the button's source ID on the spoken title. Only the row
        // and cell wrappers are synthetic. Blank titles still occupy a column.
        var headers = [Node]()
        for group in outline.children where group.role == "AXGroup" {
            for button in group.children where button.role == "AXButton" && button.subrole == "AXSortButton" {
                let title = Node(id: button.id, role: "AXStaticText", text: button.text)
                headers.append(Node(id: "\(button.id):cell", role: "AXCell", children: [title]))
            }
        }
        if !headers.isEmpty {
            rows.insert(Node(id: "\(outline.id):headers", role: "AXRow", children: headers), at: 0)
        }
        return Node(id: outline.id, role: "AXTable", children: rows, columnHeaders: Set(headers.map(\.id)))
    }
}
