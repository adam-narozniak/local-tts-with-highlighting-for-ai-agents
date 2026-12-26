import Foundation
import ReaderCore
import Testing
@testable import ChatGPTAccess

// Sanitized shape of Hermes Agent 1.1.0 conversations (both Classic and Portal
// shells) and group chat rooms. No real conversation text is included.
private func text(_ id: String, _ value: String) -> Node {
    Node(id: id, role: "AXStaticText", text: value)
}

private func paragraph(_ id: String, _ children: [Node]) -> Node {
    Node(id: id, role: "AXGroup", classes: ["wrap-anywhere", "leading-(--dt-line-height)"], children: children)
}

private func viewport(_ groups: [Node]) -> Node {
    Node(id: "viewport", role: "AXGroup",
         classes: ["size-full", "overflow-x-hidden", "overflow-y-auto", "overscroll-contain"],
         children: [
            Node(id: "content", role: "AXGroup",
                 classes: ["relative", "mx-auto", "flex", "min-h-full", "w-full",
                           "max-w-(--composer-width)", "min-w-0", "flex-col", "px-6"],
                 children: groups)
         ])
}

private func messageGroup(_ id: String, _ children: [Node]) -> Node {
    Node(id: id, role: "AXGroup",
         classes: ["flex", "min-w-0", "flex-col", "gap-(--conversation-turn-gap)",
                   "pb-(--conversation-turn-gap)", "[contain-intrinsic-size:auto_37.5rem]"],
         children: children)
}

private func turnPair(_ id: String, _ children: [Node]) -> Node {
    Node(id: id, role: "AXGroup",
         classes: ["composer-human-ai-pair-container", "relative", "flex", "min-w-0", "flex-col"],
         children: children)
}

private func userTurn(_ id: String, sticky: Bool = true, bubble: Node, extras: [Node] = []) -> Node {
    let classes: Set<String> = [sticky ? "sticky" : "relative", "group/user-message", "z-40", "flex", "flex-col"]
    return Node(id: id, role: "AXGroup", classes: classes, children: [
        Node(id: id + "-actions", role: "AXGroup", classes: ["relative", "w-full"], children: [
            Node(id: id + "-wrap", role: "AXGroup", classes: ["human-message-with-todos-wrapper"],
                 children: [bubble] + extras)
        ])
    ])
}

private func userBubble(_ id: String, role: String = "AXButton", text value: String = "Edit message",
                        children: [Node]) -> Node {
    Node(id: id, role: role, classes: ["composer-human-message", "standalone-glass", "bg-(--dt-user-bubble)"],
         text: value, children: children)
}

private func userInlineText(_ id: String, _ children: [Node]) -> Node {
    Node(id: id, role: "AXGroup", classes: ["wrap-anywhere", "block", "whitespace-pre-line"], children: children)
}

private func assistantTurn(_ id: String, markdownBlocks: [Node], extras: [Node] = [],
                           siblings: [Node] = []) -> Node {
    let md = Node(id: id + "-md", role: "AXGroup",
                  classes: ["aui-md", "prose", "w-full", "leading-(--dt-line-height)"],
                  children: [
                    Node(id: id + "-sd", role: "AXGroup", classes: ["space-y-4", "whitespace-normal"],
                         children: markdownBlocks)
                  ])
    let content = Node(id: id + "-content", role: "AXGroup",
                       classes: ["wrap-anywhere", "min-w-0", "text-pretty",
                                 "text-[length:var(--conversation-text-font-size)]",
                                 "leading-(--dt-line-height)", "text-foreground"],
                       children: extras + [md])
    return Node(id: id, role: "AXGroup",
                classes: ["flex", "w-full", "flex-col", "self-start", "overflow-hidden"],
                children: [content] + siblings)
}

@Test func hermesSurfaceViewportAndComposerMatchers() {
    let chatSurface = Node(id: "surface", role: "AXGroup",
                           classes: ["relative", "isolate", "flex", "h-full", "flex-col",
                                     "overflow-hidden", "bg-(--ui-chat-surface-background)"])
    let composerBounds = Node(id: "bounds", role: "AXGroup",
                              classes: ["relative", "flex-1", "overflow-hidden",
                                        "bg-(--ui-chat-surface-background)"])
    #expect(Hermes.isChatSurface(chatSurface))
    #expect(!Hermes.isChatSurface(composerBounds))

    let chatViewport = viewport([])
    #expect(Hermes.viewportKind(chatViewport) == .chat)
    #expect(Hermes.isThreadContent(chatViewport.children[0]))

    let placeholderColumn = Node(id: "placeholder", role: "AXGroup",
                                 classes: ["mx-auto", "flex", "w-full", "max-w-(--composer-width)",
                                           "flex-col", "gap-3", "px-6"])
    #expect(!Hermes.isThreadContent(placeholderColumn))

    let docked = Node(id: "dock", role: "AXGroup",
                      classes: ["group/composer-dock", "absolute", "bottom-0", "flex", "flex-col"])
    let popped = Node(id: "popout", role: "AXGroup",
                      classes: ["group/composer-dock", "fixed", "flex", "flex-col"])
    let form = Node(id: "form", role: "AXForm", classes: ["group/composer", "relative", "w-full"])
    #expect(Hermes.isComposerDock(docked))
    #expect(Hermes.isDockedComposer(docked))
    #expect(!Hermes.isDockedComposer(popped))
    #expect(Hermes.isComposerRoot(form))

    let roomSurface = Node(id: "room", role: "AXGroup", classes: ["flex", "h-full", "min-h-0"])
    let roomViewport = Node(id: "room-log", role: "AXGroup", subrole: "AXApplicationLog",
                            classes: ["min-h-0", "flex-1", "overflow-y-auto", "overscroll-contain", "px-4"])
    let roomColumn = Node(id: "room-col", role: "AXGroup",
                          classes: ["mx-auto", "flex", "min-h-full", "w-full",
                                    "max-w-[var(--portal-conversation-column,48rem)]", "flex-col"])
    #expect(Hermes.isRoomSurface(roomSurface))
    #expect(Hermes.viewportKind(roomViewport) == .room)
    #expect(Hermes.isRoomColumn(roomColumn))
}

@Test func hermesTurnsUserButtonMarkdownListsLinksAndSelection() throws {
    let prompt = userTurn("u1", sticky: true, bubble: userBubble("b1", children: [
        Node(id: "clamp", role: "AXGroup", classes: ["sticky-human-clamp"], children: [
            userInlineText("ut1", [
                Node(id: "dir1", role: "AXGroup", classes: ["whitespace-pre-line"], children: [text("q1", "Run ")]),
                Node(id: "ic1", role: "AXGroup", subrole: "AXCodeStyleGroup", classes: ["mx-px", "font-mono"],
                     children: [text("q2", "swift test")]),
                Node(id: "dir2", role: "AXGroup", classes: ["whitespace-pre-line"], children: [text("q3", " now.")])
            ])
        ])
    ]), extras: [
        Node(id: "reply-hdr", role: "AXButton", text: "Replying to earlier message"),
        Node(id: "hover-tail", role: "AXGroup", classes: ["pointer-events-none", "absolute", "right-2", "bottom-2"],
             children: [text("u-time", "12:00")]),
        Node(id: "branch", role: "AXGroup", classes: ["checkpoint-container"], children: [text("u-branch", "1/2")])
    ])

    let list = Node(id: "list", role: "AXList", children: [
        Node(id: "li1", role: "AXGroup", classes: ["leading-(--dt-line-height)"], children: [
            Node(id: "m1", role: "AXListMarker", text: "1. "),
            Node(id: "b", role: "AXGroup", subrole: "AXStrongStyleGroup", children: [text("l1a", "Pack")]),
            text("l1b", " water.")
        ])
    ])
    let link = Node(id: "a1", role: "AXLink", children: [text("link-txt", "Trail map")])
    let quote = Node(id: "bq", role: "AXGroup", subrole: "AXBlockQuote", children: [
        paragraph("qp1", [text("qt1", "First note.")]),
        paragraph("qp2", [text("qt2", "Second note.")])
    ])
    let reply = assistantTurn("a1", markdownBlocks: [
        paragraph("p1", [text("t1", "Check "), link, text("t2", " 🥾 first.")]),
        Node(id: "h2", role: "AXHeading", text: "Steps", children: [text("h2t", "Steps")]),
        list,
        quote
    ], siblings: [
        Node(id: "ts", role: "AXGroup", classes: ["text-(--conversation-scaffold-meta)"], children: [text("ts1", "12:01")]),
        Node(id: "footer", role: "AXGroup", classes: ["pr-(--message-text-indent)"], children: [text("dur", "2.1s")])
    ])

    let root = viewport([messageGroup("g1", [
        turnPair("tp1", [
            prompt,
            Node(id: "rg1", role: "AXGroup", classes: ["gap-(--scaffold-block-gap)"], children: [reply])
        ])
    ])])

    let parsed = Hermes.transcript(in: root, streaming: false)
    #expect(!parsed.transcript.isStreaming)
    #expect(parsed.stickyIDs == ["b1"])
    #expect(parsed.transcript.passages.map(\.message.id) == ["b1", "a1-md"])
    #expect(parsed.transcript.passages.map(\.message.role) == [.user, .assistant])
    #expect(parsed.transcript.passages[0].message.text == "Run swift test now.")
    #expect(parsed.transcript.passages[0].message.codeRanges.isEmpty)
    #expect(parsed.transcript.passages[0].runs.allSatisfy { $0.isLink })
    #expect(parsed.transcript.passages[1].message.text == "Check Trail map 🥾 first.\nSteps\nPack water.\nFirst note.\nSecond note.")

    let assistant = parsed.transcript.passages[1]
    let linkRuns = assistant.runs.filter(\.isLink)
    #expect(linkRuns.map(\.sourceID) == ["link-txt"])
    let selection = try #require(assistant.selected("1. Pack water."))
    #expect(selection.message.text == "Pack water.")
    #expect(selection.runs.map(\.sourceID) == ["l1a", "l1b"])
    let word = (assistant.message.text as NSString).range(of: "first.")
    #expect(assistant.runs.first(where: { $0.sourceID == "t2" })?.localRange(for: word) == NSRange(location: 4, length: 6))
}

@Test func hermesLeafUserButtonAndUserCodeFence() throws {
    // Leaf button: Chromium omits children and supplies visible text via text marker range.
    let leafPrompt = userTurn("u-leaf", sticky: false,
                              bubble: userBubble("b-leaf", text: "Visible marker text.", children: []))
    // User bubble with prose + fenced code block + prose.
    let fencedPrompt = userTurn("u-fence", sticky: true, bubble: userBubble("b-fence", children: [
        userInlineText("ut-before", [text("ub", "Check this:")]),
        Node(id: "fence", role: "AXGroup",
             classes: ["font-mono", "whitespace-pre-wrap", "leading-snug"],
             children: [Node(id: "code", role: "AXGroup", subrole: "AXCodeStyleGroup",
                             children: [text("uc", "let x = 1")])]),
        userInlineText("ut-after", [text("ua", "Thanks.")])
    ]))
    // Active inline edit composer must be ignored.
    let editingPrompt = userTurn("u-edit", sticky: true,
                                 bubble: Node(id: "edit", role: "AXGroup",
                                              classes: ["composer-human-message", "ui-prompt-input__container"],
                                              children: [Node(id: "ed", role: "AXTextArea", text: "Draft")]))

    let root = viewport([
        messageGroup("g1", [leafPrompt]),
        messageGroup("g2", [fencedPrompt]),
        messageGroup("g3", [editingPrompt])
    ])
    let parsed = Hermes.transcript(in: root, streaming: false)
    #expect(parsed.stickyIDs == ["b-fence"])
    #expect(parsed.transcript.passages.map(\.message.id) == ["b-leaf", "b-fence"])
    #expect(parsed.transcript.passages[0].message.text == "Visible marker text.")
    #expect(parsed.transcript.passages[0].runs.map(\.isLink) == [true])

    let fenced = parsed.transcript.passages[1].message
    #expect(fenced.text == "Check this:\nlet x = 1\nThanks.")
    #expect(fenced.codeRanges == [(fenced.text as NSString).range(of: "let x = 1")])
    let reading = Reading([fenced.passage], policy: .skip)
    #expect(reading.text == "Check this:\n\nThanks.")
}

@Test func hermesCodeBlocksProseFencesTablesAndExclusions() throws {
    let thinking = Node(id: "think", role: "AXGroup",
                        classes: ["text-[length:var(--conversation-tool-font-size)]", "text-(--ui-text-tertiary)"],
                        children: [
                            Node(id: "scratch-md", role: "AXGroup", classes: ["aui-md"],
                                 children: [paragraph("sp", [text("st", "Private chain of thought.")])])
                        ])
    let toolGroup = Node(id: "tools", role: "AXGroup", classes: ["gap-(--tool-row-gap)"],
                         children: [paragraph("tp", [text("tt", "Ran shell command")])])
    let toolRow = Node(id: "tool-row", role: "AXGroup", classes: ["group/tool-block"],
                       children: [text("tr", "Read file output")])
    let status = Node(id: "status", role: "AXGroup", subrole: "AXApplicationStatus",
                      children: [text("stat", "Hermes is working")])
    let errorCard = Node(id: "err", role: "AXGroup", classes: ["aui-error-card"],
                         children: [text("et", "Rate limit exceeded")])
    let math = Node(id: "math", role: "AXGroup", subrole: "AXDocumentMath", classes: ["katex-mathml"],
                    children: [text("mt", "x^2 + y^2")])

    let codeCard = Node(id: "code-card", role: "AXGroup",
                        classes: ["group/code", "text-[length:var(--conversation-tool-font-size)]"],
                        children: [
                            Node(id: "copy", role: "AXButton", text: "Copy code"),
                            Node(id: "shiki-pre", role: "AXGroup", classes: ["aui-shiki"], children: [
                                Node(id: "shiki", role: "AXGroup", classes: ["shiki"], children: [
                                    text("src", "print(42)")
                                ])
                            ])
                        ])
    let proseFence = Node(id: "pf", role: "AXGroup", classes: ["aui-prose-fence", "whitespace-pre-wrap"],
                          children: [text("pft", "Quoted prose.")])
    let header = Node(id: "th1", role: "AXCell", children: [text("ch1", "City")])
    let value = Node(id: "td1", role: "AXCell", children: [text("cd1", "Oslo")])
    let table = Node(id: "tbl-wrap", role: "AXGroup", classes: ["aui-md-table"], children: [
        Node(id: "tbl", role: "AXTable", children: [
            Node(id: "r1", role: "AXRow", children: [header]),
            Node(id: "r2", role: "AXRow", children: [value]),
            Node(id: "col", role: "AXColumn", children: [header, value])
        ], columnHeaders: ["th1"])
    ])

    let reply = assistantTurn("a1", markdownBlocks: [
        paragraph("p-before", [text("t-before", "Before.")]),
        codeCard,
        proseFence,
        math,
        table,
        paragraph("p-after", [text("t-after", "After.")])
    ], extras: [thinking, toolGroup, toolRow, status, errorCard])

    let root = viewport([messageGroup("g1", [reply])])
    let stop = Node(id: "stop", role: "AXButton", classes: ["portal-composer-stop"])
    let parsed = Hermes.transcript(in: root, streaming: Hermes.isStopButton(stop, label: ""))
    #expect(parsed.transcript.isStreaming)

    let message = try #require(parsed.transcript.passages.first?.message)
    #expect(message.tables.count == 1)
    #expect(message.text == "Before.\nprint(42)\nQuoted prose.\nCity\nOslo\nAfter.")
    let reading = Reading([message.passage], policy: .skip)
    #expect(reading.text == "Before.\n\nQuoted prose.\nCity\nOslo\nAfter.")
    #expect(reading.source(for: (reading.text as NSString).range(of: "After"))?.range ==
            (message.text as NSString).range(of: "After"))

    // Stop button labels: recognize classic/portal stop, reject dictation/voice/send.
    #expect(Hermes.isStopButton("Stop"))
    #expect(Hermes.isStopButton("Stop generating (Esc)"))
    #expect(!Hermes.isStopButton("Send"))
    #expect(!Hermes.isStopButton("Stop dictation"))
    #expect(!Hermes.isStopButton("Stop listening and send"))
    #expect(!Hermes.isStopButton("End voice conversation"))

    // Assistant turn with only thinking/tools (no prose yet) is not streaming speech.
    let pendingOnly = viewport([messageGroup("g2", [
        assistantTurn("a-pending", markdownBlocks: [], extras: [thinking, toolGroup])
    ])])
    let pending = Hermes.transcript(in: pendingOnly, streaming: true)
    #expect(pending.transcript.passages.isEmpty)
    #expect(!pending.transcript.isStreaming)
}

@Test func hermesGroupChatRoomTranscript() throws {
    let userMsg = Node(id: "rm1", role: "AXGroup", classes: ["group/room-message", "items-end"], children: [
        Node(id: "rm1-meta", role: "AXGroup", classes: ["items-center", "gap-1.5"], children: [text("u-name", "You")]),
        userBubble("rm1-body", role: "AXGroup", text: "", children: [text("rm1-txt", "Compare both routes.")])
    ])
    let memberMsg = Node(id: "rm2", role: "AXGroup", classes: ["group/room-message", "items-start"], children: [
        Node(id: "rm2-col", role: "AXGroup", children: [
            Node(id: "rm2-meta", role: "AXGroup", classes: ["min-h-5", "items-center"], children: [text("m-name", "Scout")]),
            Node(id: "rm2-body", role: "AXGroup",
                 classes: ["wrap-anywhere", "mt-1", "text-pretty", "leading-(--dt-line-height)"],
                 children: [
                    Node(id: "rm2-md", role: "AXGroup", classes: ["aui-md"], children: [
                        Node(id: "rm2-sd", role: "AXGroup", classes: ["space-y-4"], children: [
                            paragraph("rm2-p", [text("rm2-txt", "Take the ridge trail.")])
                        ])
                    ])
                 ])
        ])
    ])
    let room = Node(id: "room-log", role: "AXGroup", subrole: "AXApplicationLog",
                    classes: ["min-h-0", "flex-1", "overflow-y-auto", "overscroll-contain", "px-4"],
                    children: [
                        Node(id: "room-col", role: "AXGroup",
                             classes: ["mx-auto", "flex", "min-h-full", "w-full",
                                       "max-w-[var(--portal-conversation-column,48rem)]", "flex-col"],
                             children: [userMsg, memberMsg])
                    ])
    let parsed = Hermes.transcript(in: room, streaming: false)
    #expect(parsed.stickyIDs.isEmpty)
    #expect(parsed.transcript.passages.map(\.message.id) == ["rm1-body", "rm2-md"])
    #expect(parsed.transcript.passages.map(\.message.role) == [.user, .assistant])
    #expect(parsed.transcript.passages.map(\.message.text) == ["Compare both routes.", "Take the ridge trail."])
    #expect(parsed.transcript.passages[0].runs.map(\.isLink) == [false])

    // When Chromium prunes `group/room-message`, user and member IDs stay identical.
    let flattenedRoom = Node(id: "room-log", role: "AXGroup", subrole: "AXApplicationLog",
                             classes: ["min-h-0", "flex-1", "overflow-y-auto", "overscroll-contain", "px-4"],
                             children: [
                                Node(id: "room-col", role: "AXGroup",
                                     classes: ["mx-auto", "flex", "min-h-full", "w-full",
                                               "max-w-[var(--portal-conversation-column,48rem)]", "flex-col"],
                                     children: [
                                        Node(id: "rm1-time", role: "AXGroup", subrole: "AXTimeGroup",
                                             children: [text("rm1-ts", "12:00")]),
                                        userBubble("rm1-body", role: "AXGroup", text: "",
                                                   children: [text("rm1-txt", "Compare both routes.")]),
                                        Node(id: "rm2-md", role: "AXGroup", classes: ["aui-md", "text-foreground"],
                                             children: [paragraph("rm2-p", [text("rm2-txt", "Take the ridge trail.")])])
                                     ])
                             ])
    let flatParsed = Hermes.transcript(in: flattenedRoom, streaming: false)
    #expect(flatParsed.transcript.passages.map(\.message.id) == ["rm1-body", "rm2-md"])
    #expect(flatParsed.transcript.passages.map(\.message.role) == [.user, .assistant])
    #expect(flatParsed.transcript.passages.map(\.message.text) == ["Compare both routes.", "Take the ridge trail."])
}

@Test func hermesChromiumFlattenedTreeBubbleInsetsAndStickyOcclusion() throws {
    // Older virtualized turns lose `composer-human-ai-pair-container` and `group/user-message`.
    // Live turns keep `composer-human-ai-pair-container` while Chromium still prunes
    // `aui_message-group`, `aui_response-group`, `aui_assistant-message-root`,
    // `aui_assistant-message-content` and `space-y-4`.
    let oldUser = userBubble("b-old", text: "Earlier prompt.", children: [])
    let oldReply = Node(id: "md-old", role: "AXGroup", classes: ["aui-md", "prose", "text-foreground"],
                        children: [text("old-t", "Earlier answer.")])
    let oldTime = Node(id: "t-old", role: "AXGroup", subrole: "AXTimeGroup", children: [text("t-old-txt", "11:55")])

    let livePair = turnPair("tp-live", [
        userTurn("u-live", sticky: true, bubble: userBubble("b-live", text: "Current prompt.", children: [])),
        Node(id: "disc", role: "AXGroup", classes: ["group/disclosure-row"],
             children: [Node(id: "disc-md", role: "AXGroup", classes: ["aui-md", "text-muted-foreground/85"],
                             children: [text("disc-txt", "Hidden reasoning.")])]),
        Node(id: "scratch", role: "AXGroup", classes: ["aui-md", "text-xs", "text-muted-foreground/85"],
             children: [paragraph("sc-p", [text("sc-t", "Scratchpad thought.")])]),
        Node(id: "md-1", role: "AXGroup", classes: ["aui-md", "prose", "text-foreground"], children: [
            paragraph("p1", [text("t1", "First reply block.")]),
            Node(id: "bq", role: "AXGroup", subrole: "AXBlockQuote",
                 classes: ["italic", "text-muted-foreground/85"],
                 children: [paragraph("bqp", [text("bqt", "Quoted note.")])])
        ]),
        Node(id: "md-2", role: "AXGroup", classes: ["aui-md", "prose", "text-foreground"], children: [
            paragraph("p2", [text("t2", "Second reply block.")])
        ]),
        Node(id: "hover-bar", role: "AXGroup", classes: ["in-data-response-hover:opacity-100"],
             children: [Node(id: "t-live", role: "AXGroup", subrole: "AXTimeGroup", children: [text("tl", "12:01")])])
    ])

    let root = viewport([oldUser, oldReply, oldTime, livePair])
    let parsed = Hermes.transcript(in: root, streaming: false)
    #expect(parsed.stickyIDs == ["b-live"])
    #expect(parsed.transcript.passages.map(\.message.id) == ["b-old", "md-old", "b-live", "md-1", "md-2"])
    #expect(parsed.transcript.passages.map(\.message.role) == [.user, .assistant, .user, .assistant, .assistant])
    #expect(parsed.transcript.passages.map(\.message.text) == [
        "Earlier prompt.",
        "Earlier answer.",
        "Current prompt.",
        "First reply block.\nQuoted note.",
        "Second reply block."
    ])

    // Pill button insets strip border + px-3 + pr-9 + py-2 to reveal the inner text line.
    let pill = Node(id: "pill", role: "AXButton",
                    classes: ["composer-human-message", "border", "px-3", "py-2", "pr-9"])
    let insets = Hermes.bubbleInsets(for: pill)
    #expect(Hermes.inset(CGRect(x: 1302, y: 101, width: 167, height: 35), by: insets)
            == CGRect(x: 1315, y: 110, width: 117, height: 17))
    #expect(Hermes.inset(CGRect(x: 10, y: 10, width: 20, height: 14), by: insets)
            == CGRect(x: 10, y: 10, width: 20, height: 14))

    // Sticky occluder clips full-width sentence lines before the right-aligned bubble,
    // drops words completely behind it, and leaves lines below it intact.
    let stickyPill = CGRect(x: 1302, y: 101, width: 167, height: 35)
    let sentenceLine = CGRect(x: 577, y: 124, width: 877, height: 20)
    #expect(Hermes.clip(sentenceLine, outside: stickyPill) == CGRect(x: 577, y: 124, width: 725, height: 20))
    let coveredWord = CGRect(x: 1350, y: 124, width: 54, height: 20)
    #expect(Hermes.clip(coveredWord, outside: stickyPill) == nil)
    let clearLine = CGRect(x: 577, y: 148, width: 877, height: 20)
    #expect(Hermes.clip(clearLine, outside: stickyPill) == clearLine)
}

@Test func hermesSplitClippingTitlebarAndStickyPromptAlignment() throws {
    // Horizontal split sharing a rounded border pixel.
    let left = CGRect(x: 240, y: 40, width: 500, height: 700)
    let right = CGRect(x: 739, y: 40, width: 500, height: 700)
    let clippedH = Hermes.clip(left, before: right)
    #expect(clippedH == CGRect(x: 240, y: 40, width: 499, height: 700))
    #expect(!clippedH.intersects(right))

    // Vertical split sharing a rounded border pixel.
    let top = CGRect(x: 240, y: 40, width: 800, height: 350)
    let bottom = CGRect(x: 240, y: 389, width: 800, height: 350)
    let clippedV = Hermes.clip(top, before: bottom)
    #expect(clippedV == CGRect(x: 240, y: 40, width: 800, height: 349))
    #expect(!clippedV.intersects(bottom))

    // Portal frameless window reserves 46 pt titlebar; tiled pane with header stays unchanged.
    let window = CGRect(x: 100, y: 38, width: 1100, height: 800)
    let frameless = CGRect(x: 340, y: 38, width: 860, height: 800)
    #expect(Hermes.clipTitlebar(frameless, in: window) == CGRect(x: 340, y: 84, width: 860, height: 754))
    let tabbed = CGRect(x: 340, y: 76, width: 860, height: 762)
    #expect(Hermes.clipTitlebar(tabbed, in: window) == tabbed)

    // Sticky prompt drops colliding assistant anchor and stays stationary during wheel motion.
    let area = CGRect(x: 340, y: 84, width: 860, height: 650)
    let anchors = MessageAnchors(viewport: area, column: area.insetBy(dx: 40, dy: 0))
    let pinned = CGRect(x: 380, y: 96, width: 200, height: 18)
    let colliding = CGRect(x: 380, y: 112, width: 200, height: 18)
    let clear = CGRect(x: 380, y: 260, width: 200, height: 18)
    let merged = anchors.mergingSticky(["a1": colliding, "a2": clear], sticky: ["u1": pinned])
    #expect(merged["u1"] == pinned)
    #expect(merged["a1"] == nil)
    #expect(merged["a2"] == clear)

    // ScrollAlignment skips sticky prompt as motion reference and doesn't shift a pinned prompt.
    var alignment = ScrollAlignment()
    let message = ChatMessage(id: "a2", role: .assistant, text: "Moving reply")
    let spoken = SpokenRange(message: message, word: NSRange(location: 0, length: 6),
                             sentence: NSRange(location: 0, length: 12), follow: false)
    let word = CGRect(x: 380, y: 260, width: 45, height: 18)
    for (step, dy) in [(0, CGFloat(0)), (1, -12), (2, -24)] {
        let moving = clear.offsetBy(dx: 0, dy: dy)
        let raw = OverlayLayout(viewport: area, anchors: ["u1": pinned, "a2": moving],
                                word: [word.offsetBy(dx: 0, dy: dy)], sentence: [moving])
        let phase = ScrollPhase.wheel(timestamp: Double(step) / 60, interval: 1.0 / 60)
        let presented = alignment.present(raw, spoken: spoken, scroll: phase, sticky: ["u1"])
        #expect(presented.anchors["u1"] == pinned)
        if step == 2 {
            let shifted = try #require(presented.anchors["a2"])
            #expect(shifted.minY < moving.minY)
        }
    }
}

@Test func hermesMenuTargetRespectsBothBundleIdentifiers() {
    let bundled = ChatTarget(app: .hermes, pid: 11)
    let thin = ChatTarget(app: .hermesDesktop, pid: 12)
    let chat = ChatTarget(app: .chatGPT, pid: 13)
    #expect(ChatTarget.backgroundTarget(previous: nil, running: [bundled]) == bundled)
    #expect(ChatTarget.backgroundTarget(previous: nil, running: [thin]) == thin)
    #expect(ChatTarget.backgroundTarget(previous: nil, running: [bundled, chat]) == nil)
    #expect(ChatTarget.backgroundTarget(previous: bundled, running: [bundled, chat]) == bundled)
    #expect(ChatTarget.backgroundTarget(previous: bundled, running: [thin]) == nil)
}
