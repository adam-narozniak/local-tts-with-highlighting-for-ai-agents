import Foundation
import Testing
import enum ReaderCore.CodePolicy
import struct ReaderCore.Reading
@testable import ChatGPTAccess

private func leaf(_ text: String, id: String = "value") -> Node {
    Node(id: id, role: "AXStaticText", text: text)
}

private func label(_ text: String, id: String = "reply") -> Node {
    Node(id: id, role: "AXHeading", classes: ["sr-only"], text: text)
}

private func paragraph(_ children: [Node], id: String = "paragraph") -> Node {
    Node(id: id, role: "AXGroup", classes: ["Paragraph-sanitized"], children: children)
}

// Mirrors the flattened desktop AX tree. Role labels, controls, status rows
// and Markdown paragraphs are all siblings under the transcript container.
@Test func desktopConversation() throws {
    let chat = Node(id: "thread", role: "AXGroup", classes: ["thread-scroll-container"], children: [
        leaf("Unreadable outside a turn"),
        label("You said:", id: "prompt"),
        Node(id: "bubble", role: "AXGroup", classes: ["bg-user-message"], children: [
            paragraph([leaf("How does this work?", id: "question")])
        ]),
        Node(id: "time", role: "AXGroup", classes: ["text-xs", "text-tertiary"], children: [leaf("9:42")]),
        Node(id: "copy", role: "AXButton", text: "Copy message", children: [leaf("Copy")]),
        label("ChatGPT said:"),
        paragraph([
            leaf("A 🎧 ", id: "lead"),
            Node(id: "bold", role: "AXGroup", subrole: "AXStrongStyleGroup", children: [leaf("bold", id: "word")]),
            leaf(" answer.", id: "end")
        ]),
        paragraph([leaf("Next line.", id: "next")], id: "second"),
        Node(id: "file", role: "AXGroup", classes: ["group/resource-card"], children: [leaf("file name")]),
        Node(id: "progress", role: "AXGroup", classes: ["group/activity-header"], children: [leaf("Thinking")]),
        Node(id: "composer", role: "AXGroup", classes: ["footer-sanitized"], children: [
            Node(id: "draft", role: "AXTextArea", children: [leaf("private draft")]),
            Node(id: "stop", role: "AXButton", text: "Stop")
        ]),
        Node(id: "sidebar", role: "AXGroup", subrole: "AXLandmarkComplementary", children: [leaf("another chat")])
    ])
    let transcript = Transcript(chat)
    #expect(transcript.isStreaming)
    #expect(transcript.passages.map(\.message.role) == [.user, .assistant])
    #expect(transcript.passages.map(\.message.text) == ["How does this work?", "A 🎧 bold answer.\nNext line."])
    let reply = try #require(transcript.passages.last)
    #expect(reply.runs[1].range == NSRange(location: 5, length: 4))
    #expect(reply.runs[1].previousID == "lead")
    #expect(reply.runs[3].previousID == nil)
    let selected = try #require(reply.selected("old answer. Next"))
    #expect(selected.message.role == .selection)
    #expect(selected.message.text == "old answer.\nNext")
    #expect(selected.runs.first?.sourceID == "word")
    #expect(selected.runs.first?.sourceStart == 1)
    #expect(selected.runs.last?.range == NSRange(location: 12, length: 4))
    #expect(reply.selected("private draft") == nil)
}

@Test func listItemsKeepInlineStylesAndSourceOffsets() throws {
    func item(_ id: String, _ marker: String, _ children: [Node]) -> Node {
        Node(id: id, role: "AXGroup", classes: ["ListItem-sanitized"], children: [
            Node(id: id + "-marker", role: "AXListMarker", text: marker, children: [leaf(marker)])
        ] + children)
    }
    let heading = Node(id: "title", role: "AXHeading", classes: ["Heading-sanitized"], text: "Supplies", children: [
        leaf("Supplies", id: "heading")
    ])
    let list = Node(id: "list", role: "AXList", subrole: "AXContentList", children: [
        item("first", "• ", [
            Node(id: "bold", role: "AXGroup", subrole: "AXStrongStyleGroup", children: [
                leaf("🎧 Audio", id: "name")
            ]),
            leaf(": spare ", id: "detail"),
            Node(id: "inline", role: "AXGroup", subrole: "AXCodeStyleGroup", children: [
                leaf("USB", id: "port")
            ]),
            leaf("-C cable", id: "rest"),
            Node(id: "nested", role: "AXList", children: [
                item("inner", "1. ", [paragraph([leaf("Two metres", id: "length")])])
            ])
        ]),
        item("second", "• ", [leaf("Adapters", id: "adapter")]),
        item("empty", "• ", [])
    ])
    let source = Node(id: "thread", role: "AXGroup", children: [
        label("ChatGPT said:"), heading, list, paragraph([leaf("Done", id: "ending")], id: "after")
    ])
    let reply = try #require(Transcript(source).passages.first)
    let lines = ["Supplies", "🎧 Audio: spare USB-C cable", "Two metres", "Adapters", "Done"]
    #expect(reply.message.text == lines.joined(separator: "\n"))
    #expect(reply.message.codeRanges.isEmpty)
    #expect(reply.runs.map(\.previousID) == [nil, nil, "name", "detail", "port", nil, nil, nil])
    #expect(reply.runs.map(\.listMarkers) == [[], ["• "], [], [], [], ["1. "], ["• "], []])

    let reading = Reading([.init(id: reply.message.id, text: reply.message.text)], policy: .stop)
    #expect(reading.sentences.map { (reading.text as NSString).substring(with: $0) } == lines)
    let word = (reading.text as NSString).range(of: "USB-C")
    let range = try #require(reading.source(for: word)).range
    #expect(reply.runs.compactMap { $0.localRange(for: range) } == [
        NSRange(location: 0, length: 3), NSRange(location: 0, length: 2)
    ])

    let selected = try #require(reply.selected("udio: spare USB-C cable1. Two metres• Adapt"))
    #expect(selected.message.text == "udio: spare USB-C cable\nTwo metres\nAdapt")
    #expect(selected.runs.first?.sourceStart == "🎧 A".utf16.count)
    #expect(selected.runs.last?.sourceID == "adapter")
    #expect(selected.runs.last?.range.length == 5)
    #expect(reply.selected("• 🎧 Audio")?.message.text == "🎧 Audio")
    #expect(reply.selected("spare USB-C cable1. Two")?.runs.first?.previousID == "name")
    #expect(reply.selected("cable2. Two metres") == nil)
    #expect(reply.selected("Adapters• Done") == nil)
    #expect(reply.selected("AdaptersDone") == nil)
}

@Test func orderedMarkerDisambiguatesRepeatedItemsOnlyWhenUnique() throws {
    func item(_ id: String, _ marker: String) -> Node {
        Node(id: id, role: "AXListItem", children: [
            Node(id: id + "-marker", role: "AXListMarker", text: marker),
            leaf("Repeat", id: id + "-body")
        ])
    }
    let list = Node(id: "list", role: "AXList", children: [
        item("first", "1. "), item("second", "2. "), item("eleventh", "11. "),
        item("third", "• "), item("fourth", "• ")
    ])
    let source = Node(id: "thread", role: "AXGroup", children: [label("ChatGPT said:"), list])
    let reply = try #require(Transcript(source).passages.first)
    for (number, id) in [(1, "first-body"), (2, "second-body"), (11, "eleventh-body")] {
        let selection = try #require(reply.selected("\(number). Repeat"))
        #expect(selection.message.text == "Repeat")
        #expect(selection.runs.map(\.sourceID) == [id])
    }
    #expect(reply.selected("Repeat")?.runs.isEmpty == true)
    #expect(reply.selected("• Repeat")?.runs.isEmpty == true)
}

@Test func nestedFirstItemRetainsBothMarkersAndParagraphOffsets() throws {
    let inner = Node(id: "inner", role: "AXListItem", children: [
        Node(id: "inner-marker", role: "AXListMarker", text: "• "),
        paragraph([
            Node(id: "bold", role: "AXGroup", subrole: "AXStrongStyleGroup", children: [
                leaf("🎧 Audio", id: "name")
            ]),
            leaf(" adapters", id: "rest")
        ], id: "lead"),
        paragraph([leaf("Check stock", id: "stock")], id: "detail")
    ])
    let parent = Node(id: "parent", role: "AXGroup", children: [
        Node(id: "outer-marker", role: "AXListMarker", text: "10. "),
        Node(id: "nested", role: "AXList", children: [inner])
    ])
    let list = Node(id: "list", role: "AXList", children: [parent])
    let source = Node(id: "thread", role: "AXGroup", children: [label("ChatGPT said:"), list])
    let reply = try #require(Transcript(source).passages.first)
    #expect(reply.message.text == "🎧 Audio adapters\nCheck stock")
    #expect(reply.runs.map(\.previousID) == [nil, "name", nil])
    for prefix in ["10. • ", "• "] {
        let selection = try #require(reply.selected(prefix + "🎧 Audio adaptersCheck"))
        #expect(selection.message.text == "🎧 Audio adapters\nCheck")
        let reading = Reading([.init(id: selection.message.id, text: selection.message.text)], policy: .stop)
        let last = try #require(reading.words.last)
        let range = try #require(reading.source(for: last)).range
        #expect(selection.runs.last?.sourceID == "stock")
        #expect(selection.runs.last?.localRange(for: range) == NSRange(location: 0, length: 5))
    }
}

@Test func nativeAndUnstyledListItemsStillDefineParagraphs() throws {
    let list = Node(id: "list", role: "AXList", children: [
        Node(id: "a", role: "AXGroup", children: [leaf("One", id: "one"), leaf(" item", id: "tail")]),
        Node(id: "b", role: "AXListItem", children: [
            Node(id: "h", role: "AXHeading", text: "You:", children: [leaf("You:", id: "h-text")]),
            leaf("Next", id: "next"), leaf(" item", id: "end")
        ])
    ])
    let flattened = Node(id: "c", role: "AXGroup", classes: ["ListItem-sanitized"], children: [
        leaf("Last", id: "last"), leaf(" item", id: "suffix")
    ])
    let source = Node(id: "thread", role: "AXGroup", children: [label("ChatGPT said:"), list, flattened])
    let transcript = Transcript(source)
    #expect(transcript.passages.map(\.message.text) == ["One item\nYou:\nNext item\nLast item"])
}

@Test func hoverFollowsInlineStylesButStopsAtLinksWrapsAndSelectionEdges() throws {
    let bold = Node(id: "strong", role: "AXGroup", subrole: "AXStrongStyleGroup",
                    children: [leaf("blue", id: "b")])
    let link = Node(id: "link", role: "AXLink", children: [leaf("map", id: "link-text")])
    let root = Node(id: "thread", role: "AXGroup", children: [
        label("ChatGPT said:"), paragraph([leaf("The ", id: "a"), bold, leaf(" trail ", id: "c"), link])
    ])
    let reply = try #require(Transcript(root).passages.first)
    let a = CGRect(x: 700, y: -640, width: 30, height: 18)
    let b = a.offsetBy(dx: 30, dy: 0)
    let c = b.offsetBy(dx: 30, dy: 0)
    var boxes = ["a": [a], "b": [b], "c": [c]]
    func measure(_ run: Passage.Run) -> [CGRect] {
        #expect(!run.isLink)
        return boxes[run.sourceID] ?? []
    }
    for (index, box) in [a, b, c].enumerated() {
        #expect(reply.hoverLine(at: index, line: box, measure: measure) == a.union(c))
    }
    let selection = try #require(reply.selected("blue trail "))
    #expect(selection.hoverLine(at: 0, line: b, measure: measure) == b.union(c))
    for separated in [c.offsetBy(dx: 0, dy: 23), c.offsetBy(dx: 15, dy: 0)] {
        boxes["c"] = [separated]
        #expect(reply.hoverLine(at: 0, line: a, measure: measure) == a.union(b))
    }
}

@Test func codeBlockAndSelectionRanges() throws {
    let thread = Node(id: "root", role: "AXGroup", children: [
        label("ChatGPT said:"),
        paragraph([leaf("Try this:", id: "a")]),
        Node(id: "code", role: "AXGroup", classes: ["CodeBlock-sanitized"], children: [
            Node(id: "copy", role: "AXButton", text: "Copy code"),
            Node(id: "first", role: "AXGroup", classes: ["cm-line"], children: [leaf("let x", id: "b"), leaf(" = 1", id: "c")]),
            Node(id: "second", role: "AXGroup", classes: ["cm-line"], children: [leaf("print(x)", id: "d")])
        ]),
        paragraph([leaf("Done.", id: "e")], id: "after")
    ])
    let reply = try #require(Transcript(thread).passages.first)
    #expect(reply.message.text == "Try this:\nlet x = 1\nprint(x)\nDone.")
    #expect(reply.message.codeRanges == [(reply.message.text as NSString).range(of: "let x = 1\nprint(x)")])
    let selection = try #require(reply.selected("print(x)\nDone"))
    #expect(selection.message.codeRanges == [NSRange(location: 0, length: 8)])

    // Both the full reply and a selection starting inside the block should
    // resume on the same source leaf, even though their offsets differ.
    for (passage, expected) in [(reply, "Try this:\n\nDone."), (selection, "Done")] {
        let message = passage.message
        let reading = Reading([.init(id: message.id, text: message.text, code: message.codeRanges)], policy: .skip)
        #expect(reading.text == expected)
        let word = try #require(reading.words.last)
        let source = try #require(reading.source(for: word))
        let last = try #require(passage.runs.last)
        #expect(last.sourceID == "e")
        #expect(source.range == last.range)
        let block = try #require(message.codeRanges.first)
        #expect(reading.offset(in: message.id, at: block.location) == nil)
    }
}

@Test func streamingAndStaleContent() throws {
    func snapshot(_ id: String, _ text: String) throws -> Passage {
        let fixture = Node(id: "thread", role: "AXGroup", children: [
            label("ChatGPT said:", id: id), paragraph([leaf(text)])
        ])
        return try #require(Transcript(fixture).passages.first)
    }
    let initial = try snapshot("one", "Café")
    let extended = try snapshot("one", "Café is open.")
    #expect(extended.contains(initial.message))
    let edited = try snapshot("one", "Tea")
    let otherChat = try snapshot("two", "Café")
    let changedEncoding = try snapshot("one", "Cafe\u{301}")
    #expect(!edited.contains(initial.message))
    #expect(!otherChat.contains(initial.message))
    #expect(!changedEncoding.contains(initial.message))
}

@Test func rejectUnrelatedUI() {
    #expect(ChatApp(rawValue: "com.openai.codex") == .chatGPT)
    #expect(ChatApp(rawValue: "com.openai.chat") == .legacyChatGPT)
    #expect(ChatApp(rawValue: "com.google.antigravity") == .antigravity)
    #expect(ChatApp(rawValue: "com.openai.codex.helper") == nil)
    #expect(ChatApp(rawValue: "com.google.antigravity.helper") == nil)
    #expect(ChatApp(rawValue: "com.google.Chrome") == nil)
    let thread = Node(id: "root", role: "AXGroup", children: [
        leaf("ChatGPT said:"), leaf("Not a role heading"),
        Node(id: "entry", role: "AXTextField", children: [label("You said:"), leaf("Draft")]),
        Node(id: "action", role: "AXButton", text: "Stop")
    ])
    #expect(Transcript(thread).passages.isEmpty)
    #expect(!Transcript(thread).isStreaming)
}

@Test func explicitlyLabelledNativeGroups() {
    let source = Node(id: "scroll", role: "AXScrollArea", children: [
        Node(id: "prompt", role: "AXGroup", text: "You", children: [leaf("Hi")]),
        leaf("Timestamp"),
        Node(id: "response", role: "AXGroup", text: "ChatGPT", children: [leaf("Hello")]),
        leaf("Another timestamp")
    ])
    let transcript = Transcript(source)
    #expect(transcript.passages.map(\.message.role) == [.user, .assistant])
    #expect(transcript.passages.map(\.message.text) == ["Hi", "Hello"])
}

@Test func ambiguousSelectionKeepsSpeechWithoutIncorrectOverlay() throws {
    let source = Node(id: "thread", role: "AXGroup", children: [
        label("ChatGPT said:"), paragraph([leaf("Once and once and once.")])
    ])
    let reply = try #require(Transcript(source).passages.first)
    let selected = try #require(reply.selected("once"))
    #expect(selected.message.text == "once")
    #expect(selected.runs.isEmpty)
}

@Test func desktopCodeAndTableExclusions() throws {
    let cell = Node(id: "cell", role: "AXCell", children: [leaf("One cell", id: "data")])
    let source = Node(id: "thread", role: "AXGroup", children: [
        label("ChatGPT said:"),
        Node(id: "toolbar", role: "AXGroup", classes: ["ActionBar-sanitized"], children: [leaf("Swift")]),
        Node(id: "code", role: "AXGroup", subrole: "AXCodeStyleGroup", classes: ["CodeContent-sanitized"],
             children: [leaf("let ", id: "let"), leaf("n = 2", id: "n")]),
        Node(id: "table", role: "AXTable", children: [
            Node(id: "row", role: "AXRow", children: [cell]),
            Node(id: "column", role: "AXColumn", children: [cell]),
            Node(id: "header", role: "AXGroup", children: [cell])
        ])
    ])
    let reply = try #require(Transcript(source).passages.first)
    #expect(reply.message.text == "let n = 2\nOne cell")
    #expect(reply.message.codeRanges == [NSRange(location: 0, length: 9)])
}

@Test func desktopCodeToolbarFlatteningPreservesMessageOffsets() throws {
    let code = "Plain text\n🌲"
    let body = Node(id: "content", role: "AXGroup", subrole: "AXCodeStyleGroup",
                    classes: ["CodeContent-sanitized"], children: [leaf(code, id: "literal")])
    let controls = [leaf("Plain text", id: "language"), Node(id: "copy", role: "AXButton", text: "Copy code")]
    func capture(_ children: [Node]) throws -> Passage {
        let root = Node(id: "thread", role: "AXGroup", children: [
            label("ChatGPT said:"), paragraph([leaf("Start.", id: "first")]),
            Node(id: "code", role: "AXGroup", classes: ["CodeBlock-sanitized"], children: children),
            paragraph([leaf("End.", id: "last")], id: "after")
        ])
        return try #require(Transcript(root).passages.first)
    }

    let visible = try capture([Node(id: "bar", role: "AXGroup", classes: ["ActionBar-sanitized"],
                                    children: controls), body])
    let offscreen = try capture(controls + [body])
    #expect(visible.contains(offscreen.message) && offscreen.contains(visible.message))
    #expect(visible.message == offscreen.message)
    let message = offscreen.message
    let expected = "Start.\n\(code)\nEnd."
    #expect(message.text == expected)
    #expect(message.codeRanges == [(expected as NSString).range(of: code)])
    #expect(offscreen.runs.map(\.sourceID) == ["first", "literal", "last"])
    #expect(offscreen.runs.map(\.range) == visible.runs.map(\.range))
    let selection = try #require(offscreen.selected("End."))
    #expect(selection.message == visible.selected("End.")?.message)
    func reading(_ policy: CodePolicy) -> Reading {
        Reading([.init(id: message.id, text: message.text, code: message.codeRanges)], policy: policy)
    }
    #expect(reading(.skip).text == "Start.\n\nEnd.")
    #expect(reading(.read).text == expected)
    #expect(reading(.stop).text == "Start.")

    // A block without a dedicated content group can hold code directly.
    let ungrouped = try capture([leaf("Plain text", id: "literal")])
    #expect(ungrouped.message.text == "Start.\nPlain text\nEnd.")
}

@Test func desktopTableRangesAndSelections() throws {
    func cell(_ id: String, _ runs: [Node]) -> Node {
        Node(id: id, role: "AXCell", children: runs)
    }
    let heading = Node(id: "head", role: "AXRow", children: [
        cell("name", [leaf("Task")]), cell("owner", [leaf("Owner")])
    ])
    let data = Node(id: "one", role: "AXRow", children: [
        cell("a", [leaf("In ", id: "in"), Node(id: "em", role: "AXGroup", children: [leaf("progress", id: "word")])]),
        cell("b", [leaf("Ada")])
    ])
    let table = Node(id: "table", role: "AXTable", children: [
        heading, data, Node(id: "two", role: "AXRow", children: [cell("c", [leaf("Done")]), cell("d", [])]),
        Node(id: "column", role: "AXColumn", children: [heading, data]),
        Node(id: "duplicate-head", role: "AXGroup", children: heading.children)
    ], columnHeaders: ["name", "owner"])
    let source = Node(id: "thread", role: "AXGroup", children: [
        label("ChatGPT said:"), paragraph([leaf("🎧 Report")]), table, paragraph([leaf("After")])
    ])
    let passage = try #require(Transcript(source).passages.first)
    let raw = "Task\nOwner\nIn progress\nAda\nDone"
    #expect(passage.message.text == "🎧 Report\n" + raw + "\nAfter")
    #expect(passage.message.tables.map(\.range) == [(passage.message.text as NSString).range(of: raw)])
    let whole = try #require(passage.selected("Task\tOwner\nIn progress\tAda\nDone"))
    #expect(whole.message.tables.map(\.range) == [NSRange(location: 0, length: raw.utf16.count)])
    #expect(whole.message.text == raw)
    let part = try #require(passage.selected("gress Ada"))
    #expect(part.message.tables.isEmpty)
    #expect(part.message.text == "gress\nAda")
    #expect(part.runs.first?.sourceID == "word")
    #expect(part.runs.first?.sourceStart == 3)
}

@Test func selectedWordsResolveInSelectionCoordinatesAndLinksRemainReadable() throws {
    let body = "The words wrap onto a second line."
    let link = Node(id: "link", role: "AXLink", children: [
        Node(id: "style", role: "AXGroup", children: [leaf("Read ", id: "label")])
    ])
    let item = Node(id: "item", role: "AXListItem", children: [link, leaf(body, id: "body")])
    let source = Node(id: "thread", role: "AXGroup", children: [label("ChatGPT said:"), item])
    let reply = try #require(Transcript(source).passages.first)
    #expect(reply.message.text == "Read " + body)
    let selected = try #require(reply.selected("Read The words wrap onto a second"))
    let middle = try #require(reply.selected("words wrap onto a second"))
    for y: CGFloat in [-780, -806, -764] {
        let prefix = CGRect(x: 729, y: y, width: 41, height: 18)
        let frame = CGRect(x: prefix.minX, y: y, width: 169, height: 41)
        let linkPoint = CGPoint(x: prefix.midX, y: prefix.midY)
        #expect(selected.runs[0].wordHit(at: linkPoint, in: "Read ", message: selected.message,
                                         frame: prefix, previous: nil, native: NSRange(location: 2, length: 1)) == nil)
        for word in ["The", "second", "line."] {
            let span = (body as NSString).range(of: word)
            let rect = try #require(WordGeometry.rectangles(in: body, range: span, frame: frame,
                                                           previous: prefix, native: nil).first)
            let point = CGPoint(x: rect.midX, y: rect.midY)
            for passage in [reply, selected, middle] {
                let found = passage.runs.last?.wordHit(at: point, in: body, message: passage.message,
                                                       frame: frame, previous: prefix, native: nil)
                let expected = (passage.message.text as NSString).range(of: word)
                #expect(found?.offset == (expected.location == NSNotFound ? nil : expected.location))
                #expect(found?.frame == (expected.location == NSNotFound ? nil : rect))
                if expected.location != NSNotFound {
                    let line = try #require(found?.line)
                    #expect(line.contains(point))
                    #expect(!line.intersects(prefix))
                    if word == "The" { #expect(line.minX == prefix.maxX) }
                    if word == "second", passage.message.role == .selection {
                        #expect(abs(line.maxX - rect.maxX) < 0.001)
                    }
                }
            }
        }
    }
}

@Test func inlineLinkButtonKeepsItsLabelInSpeechAndSelections() throws {
    let caption = "Preferences → Reading → Word speed"
    let text = "Choose " + caption + "."
    let marker = try #require(Node.visibleLinkLabel("\u{fffc} " + caption))
    #expect(Node.visibleLinkLabel("\u{fffc}") == nil)
    let link = Node(id: "button", role: "AXButton", classes: ["align-baseline", "text-link-primary"],
                    text: marker)
    let emphasis = Node(id: "emphasis", role: "AXGroup", subrole: "AXStrongStyleGroup", children: [link])
    let chat = Node(id: "chat", role: "AXGroup", children: [
        label("ChatGPT said:"),
        paragraph([leaf("Choose ", id: "lead"), emphasis, leaf(".", id: "end")])
    ])
    let reply = try #require(Transcript(chat).passages.first)
    #expect(reply.message.text == text)
    #expect(reply.runs.map(\.isLink) == [false, true, false])
    #expect(reply.runs.map(\.previousID) == [nil, "lead", "button"])

    let reading = Reading([.init(id: reply.message.id, text: reply.message.text)], policy: .stop)
    let first = try #require(reading.nextChunk(from: 0))
    #expect((reading.text as NSString).substring(with: first) == text)
    let word = (reading.text as NSString).range(of: "Reading")
    let range = try #require(reading.source(for: word)).range
    #expect(reply.runs[1].localRange(for: range) == (caption as NSString).range(of: "Reading"))
    let part = try #require(reply.selected("Reading → Word"))
    #expect(part.runs.count == 1)
    #expect(part.runs.first?.sourceID == "button")
    #expect(part.runs.first?.isLink == true)
}

@Test func inlineFileButtonsReachSpeechAndKeepTheirOwnWordOffsets() throws {
    // The accessible name of each file button can include a destination.
    // Chromium exposes the visible caption after an attachment placeholder.
    func file(_ id: String, _ caption: String) throws -> Node {
        var node = Node(id: id, role: "AXButton", classes: ["InlineMentionFocusRing-\(id)"])
        try #require(node.suppliesText(hasChildren: false))
        node.text = try #require(Node.visibleLinkLabel("\u{fffc}" + caption))
        return node
    }
    let row = paragraph([
        try file("first", "Trail report"), leaf(" · ", id: "dot"),
        try file("second", "Day-by-day distances")
    ])
    let chat = Node(id: "chat", role: "AXGroup", children: [
        label("ChatGPT said:"), row,
        paragraph([leaf("Next stop.", id: "prose")], id: "after"),
        Node(id: "other", role: "AXButton", classes: ["FocusRing-other"], text: "Open")
    ])
    let reply = try #require(Transcript(chat).passages.first)
    let reading = Reading([.init(id: reply.message.id, text: reply.message.text)], policy: .skip)
    #expect(reading.text == "Trail report · Day-by-day distances\nNext stop.")
    #expect(reply.runs.map(\.isLink) == [true, false, true, false])
    let word = (reading.text as NSString).range(of: "distances")
    let range = try #require(reading.source(for: word)).range
    #expect(reply.runs[2].localRange(for: range) == NSRange(location: 11, length: 9))
    let selection = try #require(reply.selected("report · \u{fffc}Day-by-day"))
    #expect(selection.runs.map(\.sourceID) == ["first", "dot", "second"])
    #expect(selection.message.text == "report · Day-by-day")
}

@Test func linkChildrenAreSpokenOnceAndOtherControlsStaySilent() throws {
    let rich = Node(id: "rich", role: "AXLink", text: "Hidden metadata", children: [
        Node(id: "group", role: "AXGroup", children: [leaf("First", id: "a")])
    ])
    let button = Node(id: "button", role: "AXButton", classes: ["text-link-primary"],
                      text: "Hidden destination", children: [leaf("Second", id: "b")])
    let simple = Node(id: "simple", role: "AXLink", text: "Third")
    let image = Node(id: "image-link", role: "AXLink", children: [
        Node(id: "image", role: "AXImage", text: "asset.png")
    ])
    let unrelated = Node(id: "copy", role: "AXButton", text: "Copy", children: [leaf("Copy")])
    let source = Node(id: "chat", role: "AXGroup", children: [
        label("ChatGPT said:"),
        paragraph([rich, leaf(", ", id: "sep"), button, leaf(" and ", id: "and"), simple, image, unrelated]),
        Node(id: "footer", role: "AXGroup", classes: ["footer-sanitized"], children: [button])
    ])
    let reply = try #require(Transcript(source).passages.first)
    #expect(reply.message.text == "First, Second and Third")
    #expect(reply.runs.filter(\.isLink).map(\.sourceID) == ["a", "b", "simple"])
}
