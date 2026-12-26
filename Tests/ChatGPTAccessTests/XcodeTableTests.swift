import Foundation
import ReaderCore
import Testing
@testable import ChatGPTAccess

private func xcodeOutline(headers: [String]) -> Node {
    func cell(_ id: String, _ text: String) -> Node {
        let leaf = Node(id: id, role: "AXStaticText", text: text)
        let host = Node(id: "\(id)-host", role: "AXGroup", subrole: "AXHostingView", children: [leaf])
        return Node(id: "\(id)-cell", role: "AXCell", children: [host])
    }
    let first = Node(id: "first", role: "AXRow", subrole: "AXOutlineRow", children: [
        cell("a", "🎧 Mix"), cell("b", "Ada"), Node(id: "more", role: "AXButton", text: "More")
    ])
    let second = Node(id: "second", role: "AXRow", subrole: "AXOutlineRow", children: [
        cell("c", "Edit"), cell("d", "Ada")
    ])
    var children = [first, second, Node(id: "column", role: "AXColumn", children: [first, second])]
    if !headers.isEmpty {
        let buttons = headers.enumerated().map { index, label in
            Node(id: "title-\(index)", role: "AXButton", subrole: "AXSortButton", text: label)
        }
        children.append(Node(id: "head", role: "AXGroup", children: buttons + [
            Node(id: "copy", role: "AXButton", text: "Copy")
        ]))
    }
    return Node(id: "scroll", role: "AXScrollArea", children: [
        Node(id: "outline", role: "AXOutline", children: children)
    ])
}

@Test func xcodeTableReadsSortTitlesAndRowSourcesOnce() throws {
    let table = try #require(XcodeTable.normalize(xcodeOutline(headers: ["Task", "Owner"])))
    let turn = Transcript.Blocks(id: "reply", role: .assistant, content: [table])
    let passage = try #require(Transcript(turns: [turn], streaming: false).passages.first)
    #expect(passage.message.text == "Task\nOwner\n🎧 Mix\nAda\nEdit\nAda")
    #expect(passage.runs.map(\.sourceID) == ["title-0", "title-1", "a", "b", "c", "d"])
    #expect(passage.runs.allSatisfy { $0.isTableCell })
    let ranges = passage.runs.map(\.range)
    try #require(ranges.count == 6)
    let layout = try #require(TableLayout(headers: [ranges[0], ranges[1]],
                                          rows: [[ranges[2], ranges[3]], [ranges[4], ranges[5]]]))
    #expect(passage.message.tables == [layout])
}

@Test func xcodeTableWithoutSortButtonsKeepsTheFirstDataRow() throws {
    let table = try #require(XcodeTable.normalize(xcodeOutline(headers: [])))
    let turn = Transcript.Blocks(id: "reply", role: .assistant, content: [table])
    let passage = try #require(Transcript(turns: [turn], streaming: false).passages.first)
    #expect(passage.message.text == "🎧 Mix\nAda\nEdit\nAda")
    let ranges = passage.runs.map(\.range)
    try #require(ranges.count == 4)
    let layout = try #require(TableLayout(headers: [], rows: [[ranges[0], ranges[1]], [ranges[2], ranges[3]]]))
    #expect(passage.message.tables == [layout])
}
