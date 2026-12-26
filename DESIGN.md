# Architecture and privacy

## From chat to audio

1. **ChatGPTAccess** accepts only exact bundle IDs in
   [ChatApp](Sources/ChatGPTAccess/ChatTarget.swift). The
   [supported apps table](README.md#supported-apps) lists the corresponding
   desktop clients and verification coverage. Each `ChatTarget` combines the app identity
   with its process ID. A change of target discards old captures, pending
   requests, cursor tracking, overlays and playback before discovery begins.
   A separate discovery actor walks the Accessibility tree and hands each
   completed capture to `ChatReader`. Live geometry queries continue on
   the previous capture until the next one is ready. A snapshot provides
   ordered messages, speaker, code ranges, table cell ranges and streaming
   state. Selection is queried only by an explicit selection request.
   The transcript parser excludes editable
   fields, navigation, controls and duplicate table columns. ChatGPT
   exposes ordinary links and inline file mentions as different kinds of
   buttons. When they have no text children,
   the reader uses their visible text marker range for speech, selection
   and highlighting. The file icon placeholder is excluded from the caption
   and selection offsets. For buttons without native word positions, the
   Core Text estimate reserves space for the icon on the first line.
   A button title may contain a hidden destination and is never used as
   the label.

   In ChatGPT, discovery walks shell metadata before capturing text. The
   main area may contain a complementary region with an active tab panel.
   Only a visible `thread-scroll-container` in that panel qualifies as a
   side chat. The left sidebar, other tabs and nested web views remain
   excluded. Each pane has a separate capture, ordered transcript, source
   map, selection, motion history and set of panels. This reduces coordination
   obligations (dependencies) between two independently scrolling columns
   and limits context burden (cognitive load) when changing their layout.

   The Play action carries both pane and message identity. Only its pane can
   drive the shared player's streaming updates, cursor, Follow and highlight.
   Closing that pane cancels its pending layout and stops its playback.
   A selection reported across the web area is checked against the pane's
   bounds. When text repeats across panes, focus can disambiguate a match.

   In Antigravity, discovery matches each visible scroll view to its own
   container on the active sheet. The primary pane has a Markdown scroll
   view. A side chat has a padded scroll view inside a landmark region
   with its own composer. Empty chats keep focus for menu commands so a
   command cannot silently read the other conversation.
   Each side chat uses its scroll view's identity. Keyboard focus inside
   a composer selects that pane for menu commands. Play always names the
   pane directly. This keeps focus and streaming decisions local to the
   same container and reduces hidden obligations (unknown unknowns) when
   either layout changes.

   The scroll view ends above the composer. Its inner column sets the
   button margin. When Chromium rounds adjacent frames into each other,
   the left viewport ends at the right viewport's live left edge so each
   scroll or seek point belongs to only one pane.
   Hidden speaker headings delimit turns. User bubbles and agent Markdown
   blocks enter the shared text mapping with their original node IDs.
   Inline link buttons contribute their visible text and keep their clicks.
   Inline styles share a paragraph. Timestamps, feedback controls, nested
   web areas and math markup stay outside the reading. The composer supplies
   editor handles and a Stop button state without reading draft values.
   The optional `livePlainTextWordTargets` test starts from visible spoken
   words and checks each center against the seek result. This catches
   misses that sampling only successful pointer hits would hide.

   Claude Desktop exposes each session under a `dframe-pane`. Discovery
   outlines the top-level web areas and ignores navigation and embedded
   views. Chat uses a feed (`AXApplicationGroup`) with `AXDocumentArticle`
   rows. The hidden English speaker heading identifies the role. Only
   `cds-message-bubble` and response prose supply text, never the heading
   summary. The article ID stays fixed when a streaming paragraph changes.
   Each pane owns its editor handles, Stop state and header. The Chat
   header overlays the feed, so it clips both hit testing and highlighting.
   Code uses a virtual scroller and can expose a prompt as an
   `epitaxy-user-turn` or separate paragraphs and lists. A Code reply
   can span several virtual rows. Only its first row has the article ID,
   even when that row contains a tool call. If that row unloads, the first
   mounted message row anchors the remaining reply. A nested
   `epitaxy-side-chat` owns its focus and Stop state even while empty.
   Fences use the same UTF-16
   mapping as the other hosts. Terminal output, tool and approval cards,
   composer drafts and MathML are excluded. Test the sanitized layouts
   with `swift test --filter claude`. The Code layout is based on the
   installed renderer and fixtures. Only Chat was verified in a live session.

   OpenCode Desktop's native Rune interface exposes a `timeline` document
   (`AXDocument`) inside each session's `scroll-<session>` region. The region
   supplies the viewport. Only mounted rows in that document contribute
   text. A `u-<id>` row supplies its `text-<id>` prompt body, skipping the
   duplicate heading. A `t-<id>-<ordinal>` row supplies its matching
   `-markdown` body. This keeps tools, thinking, drafts and sidebar text
   outside the transcript. The reader queries `AXBoundsForRange` on the
   text leaves that expose word positions. The session key is scoped to
   the process, so unloading every original row during a scroll keeps
   speech running. A different session ends playback. While the composer
   shows Stop, the reader waits for a missing streaming reply to return.
   The native paragraph retains its UTF-16 link ranges across refreshes.
   Hosts without a stable session key still require overlapping message IDs.

   Devin Desktop retains the Windsurf bundle ID `com.exafunction.windsurf`.
   Inside `message-history`, the reader identifies `group/message-wrapper`
   rows by their “User message” and “Devin message” Accessibility labels.
   Named agents use the same reply layout with a custom speaker label.
   Play buttons sit inside the history's padded gutter in narrow panes.
   Chromium can flatten the Markdown container, leaving paragraphs
   directly inside the message body. The folding container limits
   highlights to visible lines. Tool output, drafts, editor content and
   unrelated embedded views stay outside the transcript. A signed-in
   Devin Local session on 3.18.13 verified word targets, sentence bounds
   and link handling. Split chats use sanitized fixtures.

   T3 Code (`com.t3tools.t3code`) and Devin share a metadata scan.
   Each parser identifies the message bodies before the reader queries
   their text. In T3, each `messages-timeline-scroll` owns its own
   playback state. Prompts use the message bubble and replies require
   the “T3 Code” speaker heading. The composer supplies the lower
   viewport boundary and per-thread streaming state. List slots can be
   recycled, so loaded rows are ordered by their screen positions.
   A synthetic thread in an isolated 0.1.18 desktop profile exercised
   both speakers, links, code, a table and scrolling without a provider
   request. Split panes and streaming have fixture coverage.

   Cursor scopes each `composer-messages-container` to its enclosing
   composer. Read-only prompt fields and Markdown sections identified
   by the enclosing bubble's ID supply the text. Chromium can lift a
   table out of its section, group the header row separately and expose
   links as generic groups. The parser normalizes these before mapping
   the source offsets. A pinned prompt clips the reply beneath it.
   To detect generation the reader checks the prompt Stop control
   and the send button's icon, including the flattened Stop glyph.
   Cursor 2.4.21 rendered synthetic rows in an isolated profile under
   the welcome screen. Discovery suppresses covered chats. Separate
   Electron fixtures exercise the interactive geometry.

   Visual Studio Code uses an `interactive-session` for each integrated
   Chat view and editor. The reader matches request and response rows
   with the corresponding item and reads only rendered Markdown. It
   skips embedded editors. Virtual list slots change order, so the reader
   sorts by Monaco row index and coalesces the pinned prompt with its
   original. The response loading class drives streaming. The history
   popup remains in Accessibility hit tests even when hidden. The reader
   checks the rail's revealed state and reserves its handle for VS Code.
   Tests used imported synthetic chat JSON and an offline development
   participant in an isolated 1.148.0 profile. Neither is required at runtime.

   Kiro embeds its agent in a pair of nested webviews. Discovery checks
   the `vscode-webview` URL for the built-in `kiro.kiroAgent` extension
   before entering either frame. Chromium reuses numeric node IDs across
   these renderers, so the reader uses the process and native AX element
   identity. Kiro 1.7.76 exposes Markdown paragraphs as direct timeline
   children. The reader uses the checkpoint, speaker label, message actions
   and bubble alignment to group these paragraphs. A code block that
   becomes an empty Accessibility group retains a newline marked as code,
   with no glyph or spoken placeholder. The input controls
   indicate a running reply. The eight-point text margin leaves no room
   for Play, so replies use the space after the speaker label. To verify,
   use an empty folder and two sample prompts long enough to show a
   scrollbar. Check that the first turn remains available as the second
   reply grows and that the list and code line breaks survive scrolling.

   Xcode 27.3 uses a SwiftUI list under an editor context. The same
   hosting view must contain the prompt scroll area, attachment menu
   and submit or stop button. Only after matching those controls does
   the reader query transcript text. A prompt has two context menu
   actions and assistant text has one. The list identifies the pane.
   A reply can lose its first paragraphs while streaming, so the reader
   retains a prefix only across overlapping native parts in that pane.
   Native attributed text supplies link ranges. Each selection is scoped
   to one text source. The reader treats monospaced code cards as code
   and maps table outlines by row. Code and sort button labels have no
   glyph bounds. Verify in an empty workspace with a local ACP agent
   streaming alternating prose and code, a table and a repeated reply.
   Check the editor after the first prompt scrolls out of the list.

   In Hermes Agent, discovery walks metadata inside the root web area to
   locate each visible chat surface (`bg-(--ui-chat-surface-background)` with
   `isolate` and `flex-col`) or group chat room surface, skipping hidden and
   `invisible` tabs. Each 1-on-1 chat surface pairs its `aui_thread-viewport`
   scroll container (validated by its `max-w-(--composer-width)` `min-h-full`
   content column) with its local composer dock. The composer supplies editor
   handles for selection exclusion, streaming Stop button detection (both
   Portal `portal-composer-stop` and Classic `"Stop"`), and—when docked
   rather than popped out as `fixed`—the bottom clipping boundary at
   `group/composer` so highlights and Follow stay above the composer while
   preserving Portal mode's fade margin. In frameless Portal windows where
   the viewport starts at the window's top edge behind an `aria-hidden`
   titlebar scrim, `Hermes.clipTitlebar` reserves the standard 46-point
   header band so highlights stay below the titlebar and the transport bar
   remains inside the window. Adjacent split-view panes clip any shared
   Chromium-rounded horizontal or vertical border pixel to the later pane.

   Hermes message groups contain turn pairs (`composer-human-ai-pair-container`)
   and standalone assistant turns, though Chromium prunes intermediate wrappers
   (`aui_message-group`, `aui_response-group`, `aui_assistant-message-root`,
   `aui_assistant-message-content` and `space-y-4`) in the live Accessibility
   tree and flattens offscreen `[content-visibility:auto]` turns directly under
   `aui_thread-content`. `Hermes` therefore keys user turns by their
   `composer-human-message` node ID and spoken assistant turns by each
   `aui-md` block's node ID so identities remain stable across virtualization.
   Desktop 1-on-1 user prompts render `composer-human-message` as an
   `AXButton` with `aria-label="Edit message"`. `Capture` and `Transcript`
   descend into its text children when exposed (or read its text marker range
   when Chromium flattens the button to a leaf), never using `AXTitle`, reserve
   its clicks for the host editor, strip its border and pill padding before
   projecting word highlights, and clamp highlights to `sticky-human-clamp`
   when collapsed. Assistant turns collect spoken `aui-md` blocks, unwrapping
   Streamdown's `space-y-4` container when present while keeping `group/code`,
   `aui-shiki`, `shiki` and user `font-mono`+`whitespace-pre-wrap` fences as
   code blocks and `aui-prose-fence` as prose. Thinking disclosures
   (`group/disclosure-row` and muted `aui-md` scratchpads with
   `text-muted-foreground/85`, while preserving ordinary blockquotes), tool
   groups (`gap-(--tool-row-gap)`), tool rows (`group/tool-block`), error
   cards, status indicators, timestamps (`AXTimeGroup` and scaffold meta),
   branch pickers, hover action bars (`in-data-response-hover:opacity-100`),
   edit composers and KaTeX MathML stay excluded. Group chat rooms
   (`AXApplicationLog` with `data-room-transcript-column`) extract user and
   member messages whether `group/room-message` is preserved or flattened,
   without speaker metadata rows or room controls.

   Because Hermes pins the active user prompt with `position: sticky` by
   default, pinned user turn IDs are tracked separately from monotonic
   non-sticky rows. `PaneReader` runs `ScrollingButtons` and binary-search
   windowing over non-sticky turns, walks back to the preceding sticky turn
   that owns the visible turn pair, drops any assistant Play button that would
   collide within 36 points of a pinned prompt button, clips assistant
   highlights and hit targets against the floating sticky bubble so neither
   paints or seeks through the pinned prompt, and excludes sticky IDs from
   `ScrollAlignment`'s wheel-motion reference so a stationary pinned prompt
   never freezes motion prediction for scrolling replies.
2. **ReaderCore** builds a reading from contiguous source slices. It
   supplies both directions of the mapping between the spoken text and
   the source message. Only included ranges can be used to seek. All text
   offsets use UTF-16, including after emoji or skipped blocks. Table
   options are frozen for each reading. Generated row numbers and repeated
   column labels have no source range. A streaming table waits for the
   last row before announcing its size.
3. **LocalTTS** owns a ReadingPlan for the selected turns, speaker
   choices, code policy and table options. The player owns the accepted
   Reading and audio clock. A completed reading keeps its transcript,
   words, sentences, progress and prepared audio. Only the source spans
   can move. A full remap requires identical prose and table layouts on
   the same sides of the skipped regions in each turn, followed by an
   exact UTF-16 transcript check. A selection retains its original limits.

   Only the final turn may grow. ReaderCore compares sections of literal
   prose, including withheld table cells, separated by skipped regions.
   A split or merge across whitespace keeps one region. Existing prose
   must remain in order, and playback must independently accept the
   spoken prefix. A surviving code leaf that loses its wrapper remains
   excluded. Keep observed code coverage and table structure even if
   an unrelated part of that snapshot was incomplete.
   When nodes are replaced, match the accepted lines in order within
   each marked region, ignoring whitespace. Consume matched characters
   once, even when a line is split across several wrappers. Keep evidence
   from incomplete scans separate from this check. Hold an
   uncertain continuation if missing code reappears there or if a table
   loses a header, row or cell position. A prior quotation in accepted
   prose stays part of that prose.

   Stop at code keeps the first boundary observed on a matching text
   prefix, including when a table before it is still incomplete. A later
   capture can release that table without releasing the code. If a
   missing row moves the boundary inside a previously accepted table,
   keep the end of that table as the provisional limit until the code
   marker returns with the rows intact. A changed prefix needs a fresh
   marked boundary.

   A partial capture never replaces the trusted source. With generation
   active the reader checks again at the next discovery (normally about
   650 ms). After the Stop control disappears it permits two more scans,
   roughly 1.3 seconds plus scheduling and capture time. If the ambiguity
   persists, finish the accepted text without the uncertain tail. Only
   a matching final turn can release a withheld table. A different turn
   or a conflicting edit ends the stream. Stopping, including on synthesis
   failure, ends background discovery for that reading.

4. **Kokoro** receives one short passage at a time over private pipes.
   Audio and word timings return together. If the tokenizer finds no
   speech tokens, for example in a standalone separator between links,
   the helper reports that explicitly. The player advances past that
   range without adding audio time or changing source offsets. Genuine
   synthesis errors still stop playback. The player preloads one more
   passage. A four-entry memory cache and the worker expire after 90
   seconds of inactivity. Seeking uses the acoustic start. Highlights use
   the adjusted visual start and the audio player's clock.
   The optional shorter pauses setting is part of the Kokoro cache key.
   The worker trims quiet edges after alignment and adjusts all timestamps
   together. An active clip retains its original clock when the setting changes.

   **Mac voices** speak directly through AVSpeechSynthesizer up to 2×.
   Higher native speech rates vary widely between voices. Above 2×,
   render one passage at normal speed and record each UTF-16 word range
   at the current audio frame. The audio and word times use the same
   player as Kokoro, so the speed control scales both clocks together.
   If a voice cannot supply usable audio and ranges, speak the passage
   directly at up to 2×. The audio stays in memory.

   The player uses measured audio durations as they become available
   and estimates unsynthesized text at 175 words per minute. Elapsed and
   total seconds both use the current rate. Pauses and generation delays
   do not advance the playback clock.
5. The reader requests detailed text layout once per supported app
   process. It reads back `AXEnhancedUserInterface` because the renderer
   can accept the request even when the setter reports an error. On quit,
   Local TTS turns it off only if it was previously off and Local TTS
   successfully enabled it. The request uses existing Accessibility access.
   Only the overlay layer converts Quartz screen coordinates into AppKit
   coordinates. By default the
   overlay receives only rectangles and colors. Its word tint replaces
   the sentence tint inside the word so the two layers cannot obscure
   the original glyphs. Accessibility cannot change another app's text
   color. Only the optional custom text color mode supplies a word to
   redraw, and only for a complete word that fits on one line.

## Menu bar

The waveform status item has a native NSMenu. AppKit handles placement,
keyboard navigation and dismissal. StatusMenu updates existing rows on
opening. Shortcut labels are display-only badges so the opt-in shortcut
handler remains the single owner of key registration. Signed builds with a
configured Sparkle EdDSA key also expose a reused **Check for Updates…** row
that switches in place to **Update Available** when a scheduled check finds a
newer release. Background update checks use Sparkle's gentle reminders and
never steal focus from the active chat. While Settings, an update window, or
the first-run Accessibility setup guide is visible, overlay controls stay
hidden.

When Accessibility permission is not yet granted, Local TTS opens **System
Settings → Privacy & Security → Accessibility** and docks a compact native
translucent companion card flush beside System Settings using live WindowServer
bounds (choosing the right or left edge on the same display). The card animates
a directional drag cue toward System Settings (respecting Reduce Motion),
exposes `Bundle.main.bundleURL` via a native AppKit `NSDraggingSource`
(`mouseDownCanMoveWindow = false`, `acceptsFirstMouse = true`) so users can drag
`Local TTS.app` straight into System Settings without opening Finder, offers an
explicit user-triggered **Reset old entry** action (`tccutil reset Accessibility
<bundleID>`) for stale dev-signed TCC entries, and closes automatically once
`ChatReader.isTrusted` becomes true.

An error can request the menu from a playback task. Opening a menu
synchronously inside a main-queue block stalls other queued work until
the menu closes. Schedule that click on the default run loop so playback
and highlighting can continue during menu tracking. The optional menu
preview tests this with a synthetic reading and captures only the test
process's menu window. ScreenCaptureKit is confined to the test target.

## Scrolling and input

ChatOverlays disables window animation for the highlight, playback bar
and Play buttons at creation. AppKit can report the correct frame while
WindowServer is still scaling a panel or fading out its predecessor.
The positioning test samples WindowServer bounds and opacity starting
with the first committed frame. Moving or resizing even a click-through
panel at a sentence boundary can make the host restore its I-beam under
a stationary pointer. The highlight panel stays fixed to the reading pane.
Only the old and new ink need repainting. Missing word bounds clear the
ink without taking the panel offscreen. The test checks both the panel
and its contents as the sentence changes size. The bar uses the same whole-point origin
for placement and pointer exclusion, including at odd viewport widths.

One geometry request shares text frames between the button, sentence
and word. This removes duplicated decisions about positions and limits
edit spread (change amplification) when ChatGPT changes its layout.
Both speakers use the same transcript column. ScrollingButtons measures
the first glyph of each message, including half a viewport of surrounding
rows. A binary search bounds the work in long chats. Measure the first
row again before saving this layout to reject a mid-read scroll.

The next scroll frame needs one glyph position to translate the column.
The glyph range remains measurable above the viewport, where several
element frames can share the same clipped position. This removes
coordination obligations (dependencies) between individual row updates
and limits edit spread (change amplification) in the scroll calculation.
Refresh the column at rest, on a new snapshot, after the buffer runs out
or when the viewport, margin or reference glyph changes shape. If a
range is missing, use the ordinary frame-based layout. Only a ChatGPT
side tab may use the last glyph of a clipped reply as a fallback. Both
Antigravity and Hermes Agent panes keep Play on the opening line throughout
scrolling.
Keeping this decision independent of the divider geometry removes a
coordination obligation (dependency) and reduces the context burden
(cognitive load) of changing the layout. A clipped one-point frame alone
can never create a button. A 16-point margin fits a 15-by-30-point target.

A text element's AXFrame can cover a bold prefix and several lines of
body text, including blank areas. RenderedText queries AXBoundsForRange
for the words in the requested UTF-16 range and groups their measured
boxes by baseline. A word that spans lines splits at character boundaries
until each piece fits on one line. Each piece seeks to the same word.
ChatGPT can put a space before or after a formatting change in either
text run or in a separate run. Its measured width joins the sentence
highlight on that line. The space stays outside the word click targets.
The word boxes also define the line over which the pointer can travel.
There is no font, indent or column-width estimate on this path.

The renderer reports full word coordinates even for partially scrolled
paragraphs. Clip those coordinates to the current viewport after measuring.
For collapsed ChatGPT quotations, intersect the viewport with the text
element's visible frame and bypass the translated sentence cache. This
keeps hidden words from painting over the expand button and the next line.
Empty native results during the initial layout pass suppress the marker.
On interfaces without detailed layout, Core Text still projects from the
available text frame. This fallback restores clipped runs only when their
full height and inline prefix were measured at the same width and text.
Link buttons with no text child can also use this fallback if ChatGPT
provides only a visible label and a button frame.

Markers like “1.” and “•” identify selections but stay out of speech.
For nested lists the source map retains markers in outer-to-inner order.
Matching the complete marker avoids confusing “1.” with part of “11.”.

While the chat is frontmost, the first wheel event or scrollbar drag
requests a position immediately. ScrollTracking then uses a display link
on the screen containing most of the conversation. Wheel events including
momentum extend the same session through 250 ms of quiet. The normal
monitor and speech callbacks yield to the display clock during that time.
At most one sample is in flight per pane. A read-only Accessibility hit test at
the center of the transcript encourages Chromium to refresh cached frames.
The hit result is discarded. An idle read spanning a whole gesture is
discarded too. If a row moves without a wheel event, for example during
Follow, switch to display frames until movement stops. Keep tracking
when the mouse pauses with the scrollbar thumb held.

The start of a display frame can precede ChatGPT's position update.
ScrollTracking samples line scrolling halfway through a refresh and
pixel scrolling three quarters of the way through. Smooth wheels can
deliver precise pixel deltas close to the two-thirds mark, racing a
position read there. Sample after that update and reserve at least 4 ms
for measurement and drawing when the callback arrives in time. Leaving
the chat or switching displays cancels the pending sample.

ChatGPT animates a mouse notch over several frames. WheelMotion uses the
last two measured vertical steps of the same reference. It can move the
overlays ahead by up to three quarters of their consistent movement,
capped at 12 points.
Unequal steps reduce that allowance. Leave the last two points alone,
or four when slowing down to prevent a backward step at rest.
One repeated position holds the previous presentation for a refresh.
A second repeat, direction change, missed frame, reflow or input change
clears the correction. Limit the lead to the remaining distance above
the composer. Ordinary pixel input and scrollbar drags use no prediction.

At the bottom, Chromium can move the painted text while both AXFrame
and AXBoundsForRange remain stationary. The outer transcriptContent
frame ends at the composer within one point of rounding. Its inner
column includes a different margin. If the end is clipped by the scroll
area or the composer is missing, the distance is unknown.

BottomBounce tracks precise gestures only. Subtract the remaining
distance before computing the stretch, and only start drawing it on a
confirmed bottom measurement. A release can carry zero input. Keep
sampling during a held pull and the return, with a two-second timeout
for a missing release. On reversal, the measured document motion first
unwinds the residual stretch. The displacement is an estimate based on
Chromium's [macOS rebound curve](https://raw.githubusercontent.com/chromium/chromium/main/third_party/blink/renderer/platform/widget/input/elastic_overscroll_controller_exponential.cc)
and [gesture handling](https://raw.githubusercontent.com/chromium/chromium/main/third_party/blink/renderer/platform/widget/input/elastic_overscroll_controller.cc).
Local TTS does not change the chat's scroll behavior or system settings.

ScrollAlignment applies the displacement once to the button targets,
word and sentence before clipping. Use the inverse shift when locating a
clicked word. Sharing that shift removes duplicated decisions and limits
edit spread (change amplification) when the animation changes.

ScrollAlignment advances the motion history once per accepted measurement,
after any retry. Retain one visible row across changes in the spoken word
and sentence. When the start of a long message is out of sight and no
other rows are visible, use the spoken line instead. Changing the reference
resets the history. Apply one translation to all button panels (including
their click targets), the word and sentence before clipping. If playback
advances during measurement, request another pass before drawing any of
them. This removes duplicated decisions about wheel compensation and
limits edit spread (change amplification) when tuning it.

The last settled measurement gives ScrollingHighlight the unclipped
sentence lines and individual words. During vertical scrolling, one
native range supplies the displacement for both. Clip after moving so
reversing direction can reveal the original line. Sharing this measurement
removes duplicated decisions about position and limits edit spread
(change amplification) when word or line geometry changes.

A new capture, sentence, viewport, or change in the reference range's
width, height or horizontal position requires fresh measurements. Compare
the same native range before and after measuring a sentence. If it moved,
retry once during scrolling. If it moved again, draw only the current
word for that frame. Sentences over 2,048 UTF-16 units and runs without
native bounds keep the ordinary viewport-limited path.

Custom lettering, if enabled, pauses while
scrolling and resumes when the position settles. Wheel gestures
over a Play panel go directly to the chat process. Look up the window
under the panel and verify its owner before forwarding. The receiving
window needs its window number and the original point relative to its
top-left corner. Posting globally at an offset moves the system pointer.
Preserve the unit, fractional deltas, timestamp, modifiers and momentum
phases so ChatGPT can animate a notch as usual. A tag prevents
re-forwarding. Scrolling the spoken word out of
view suspends auto-follow until the word returns or Follow is turned on.

### Keeping a reading aligned across refreshes

ChatGPT can flatten a code toolbar when the block leaves the viewport.
In one layout the language label sits in an excluded action bar. In the
other it appears as a text sibling before the code body. Including
“Plain text” and a newline in only one layout changed the message by
11 UTF-16 units. The parser now recognizes that header by its structure
so the same words inside the code body remain readable.

Previously, discovery replaced the live text runs while completed playback
kept its original message and offsets. The safety check for edited text
compares the entire captured prefix. A change even *after* the spoken word
therefore disabled highlighting, Follow and seeking. Speech continued
from its prepared text. Ignoring the mismatch would also point later
words at the wrong characters. Keeping the message and both directions
of its mapping together reduces coordination obligations (dependencies)
between discovery and playback.

The overlooked assumption was that the same spoken words always have
the same serialized source. The inverse assumption is also unsafe.
A repeated sentence can keep the same text while losing its link or
changing which occurrence a source ID identifies. A single whole-turn
comparison cannot establish both speech continuity and screen position.

Discovery now retains only pane-scoped source IDs, ranges and roles with
each accepted message. On a changed capture, ChatGPTAccess projects the
independently identifiable runs into accepted coordinates. A run must
still be unique in both captures, have the same role and match the exact
UTF-16 text. Changes to skipped regions can move source offsets, but
existing anchors carry their roles and surviving identities forward.
A word split across styles must remain contiguous and form a whole word
in both texts. When text is unchanged, compare character ranges for
links, table cells and code across any number of inline leaves. Preserve
link ranges separately so a caption merged into ordinary prose cannot
acquire a seek action or prevent later prose from playing. Shift ranges
by their prose section's UTF-16 position, including paragraph separators
that have no corresponding text leaf.
Word, sentence, Follow and click lookup use the same map.
The map expires with each capture. Missing or contradictory local
evidence hides the affected range until a usable capture arrives. Never
search for a similar string elsewhere in the chat. This removes a hidden
obligation (unknown unknown) to revalidate distant paragraphs before
drawing a word. It also keeps AX objects inside the discovery and layout
actors. A complete replacement of both IDs and content may temporarily
leave no safe anchor. Discovery cannot prove that text first observed
without any structural role was originally code.

The original code fixture covered one layout. A stationary check that
samples visible words can skip every word with missing bounds. Keep both
toolbar layouts in the fixtures and test a change in skipped content
independently. The opt-in continuity check starts with every expected
spoken word, refreshes the capture as Follow scrolls, and fails if any
word or sentence stays missing. It also checks that the last word moves
into view and that each non-link word's center resolves to that word.

Chromium includes the area behind the composer in its scroll view. A
request to reveal a word there can succeed without moving the text.
For a covered word, Follow first looks within the passage for an element
extending past the bottom of the scroll view. Even a partially clipped
last line can trigger a scroll. If the entire reply fits behind the
composer, ChatGPT can use the first run of the immediately following
message in the same pane. Get that order from the live capture so Follow
works with Play buttons hidden and never needs to extend the reading.
Selections cannot borrow a neighboring message.

Both searches share a limit of 16 measured runs. A target must overlap
the column horizontally and have its center within half a readable
viewport below the word. A tall table cell can have a nearer neighbor
on its own row. If no suitable element is available, Follow targets the
original text element. Manual scroll tracking suppresses these actions.
The spoken range and seek target always stay on the original word.

A word click is resolved on release. The reader ignores selection drags
and checks the actual hit against the current reading's source ranges.
A fresh Accessibility hit test updates positions after scrolling. Linked
text remains readable, but clicking it is left to the host app. A wrapped
link's enclosing frame can include prose before and after the link. Check
the measured rows before discarding a click in those empty corners.
Translate the result with the same source map that began the lookup.
New clicks or replacement playback cancel pending lookups, including a
click made while the replacement was loading. A successful click resumes
speech at the word and restores the user's Follow preference.

Hover and click share the same word lookup. Only hover uses a second
rectangle covering adjacent text on the same line. The sentence and
hover calculations share the rule for joining measured fragments across
inline formatting. This lets the hand travel across spaces and changes
of style while the next word is checked. A pause in a gap releases the
hand. Clicks always check the exact word again.
The line stops at selection edges, links, wraps and the last visible
character. Scrolling and dragging cancel pending lookups.

ChatGPT sets its I-beam on mouse movement. Local TTS uses a per-process
Quartz event tap to handle mouseMoved notifications on the current text
line while the hand is up. macOS still moves the pointer. The callback
uses cached geometry and queues Accessibility work outside the callback.
Other hover notifications pass through. The filter never receives clicks,
drags, scroll events or keystrokes. Dismissing the hand invalidates the tap.

The NSCursor extension from the macOS JavaRuntimeSupport framework sets
the standard AppKit pointing hand while the host app keeps focus. This requires
no Java installation. Background cursor changes are enabled only around
each call to set the cursor. Moving even an unrelated window can reset
the hand well after the hover begins. While it owns a seekable word,
Local TTS checks the system cursor shape every 8 ms, shortening the
interval to 2 ms during the first 350 ms and for a frame after movement.
These checks do not request new Accessibility geometry. When leaving
text, it stops checking and restores the
previous cursor only if the hand it set is still showing. If the tap or
cursor support is unavailable, click seeking still works.

The packaged test script runs Swift tests serially. Speech setup and
window measurements share the main actor with cursor tests and can
otherwise delay pointer updates past their deadlines. AppKit mouse tracking
runs in a separate process so its event loop cannot interrupt the
asynchronous speech tests.

For a manual check, use a visible prompt and reply. Start playback at the
edge of a Play circle, then scroll over that button with the mouse stationary.
Check that the chat moves under the pointer and the pointer stays put.
Scroll the spoken line away and back. Reverse direction as the spoken word
changes lines, then let a flick coast to a stop. Check that the chat retains
focus, the header stays fixed, and each decoration stays on its own line.
Repeat in a narrow pane and
on a wrapped list item with a bold label. Check both the first word after
the label and the first word on the next line against the original text.

Panel placement and text alignment are distinct measurements. The wheel
replay uses relative motion from a 60 Hz wheel burst and models a one-frame
delay in the reader. Compare the displayed line with the independently
moving target every frame, including the deceleration and reversal.
The separate button test passes irregular timestamps and relative text
positions from a physical wheel to the layout code. It checks alignment
between panels during playback, pause and idle. Neither test measures
the timing of screen pixels.
The bottom bounce replay compares actual offscreen panel positions with
relative text motion measured from a recording. The input is reconstructed
because video does not contain wheel events. For a live visual check,
record a selected area spanning the buttons and the first line in a
sample conversation. A single-window recording excludes the floating
panels. Scroll past the end, hold, release, and reverse partway through
another bounce. Check both the maximum separation and the settled position.
For a live comparison, drive line-unit events independently of the display
clock. Sample the old and new panels' WindowServer bounds before repainting
and compare their displacement with a separate native glyph range on the
same line. Report large offsets and changes in offset separately. This
measures alignment with Accessibility geometry, which can itself lag the
pixels on the display. Keep only relative distances and timing.

While reading and while paused, move back and forth inside a long word,
then sweep through several words at different speeds. Check the system
cursor during movement. It should stay a hand across the spaces, release
when parked in a gap, and leave nearby links and controls interactive.
Leave the pointer on one word in a list for several sentence changes.
The hand should stay visible there, including during speech pauses and
when jumping between items while paused. Run this check separately from
AppKit tests that reposition real windows.

Keeping app-specific knowledge inside ChatGPTAccess limits coordination
obligations (dependencies) and edit spread (change amplification) when the
desktop UI changes. The shared source map reduces information opacity
(obscurity) and context burden (cognitive load) around text offsets.

## Data handling

Accessibility is a broad macOS permission. The app directs its reading
queries to the selected supported app process. It checks focus to decide when to
show controls. The scroll monitor checks positions and motion in the
conversation area while that chat is active. It stores no event history.
During an active or paused reading, the app observes left
mouse presses, drags, releases and pointer movement for word seeking
and the pointing hand. The hover filter targets only the frontmost
chat process. Single click is the default. Choosing Off removes
the observer and filter.
Keyboard shortcuts are unassigned and off by default, including on upgrade
from the fixed bindings. The local recorder listens for a chord only during
an explicit recording in Settings. It saves the chosen key and modifiers.
The global shortcut handler receives registered shortcut IDs. The app does not use screen recording, clipboard
access, browser automation, a ChatGPT API key or a speech server.

The current message snapshot, selected passage and recent speech can
remain in memory until replaced or the app exits. The app stores preferences
in local UserDefaults. It does not write chat history or audio files.
Speech generation and chat highlighting run 100% offline. The Kokoro helper
disables ONNX Runtime telemetry before the native library loads. Build-time
downloads and their pinned digests are described in the
[speech notes](Kokoro/README.md).

Signed release builds include [Sparkle 2](https://sparkle-project.org) for
optional automatic updates. When enabled (the default; opt out in **Settings →
About**), Sparkle checks GitHub Releases (`appcast.xml`) over HTTPS without
sending system profile telemetry (`SUEnableSystemProfiling = false`) and
verifies update downloads against the bundled Ed25519 public key and macOS
code signature. Disabling automatic update checks stops all background network
requests; manual **Check for Updates…** still checks on demand. See
[docs/licensing.md](docs/licensing.md) and [docs/release.md](docs/release.md).

Quit Local TTS, remove its Accessibility entry and delete the app to
uninstall. To also remove local settings, run
`defaults delete com.usefulfirst.local-tts-macos` after quitting.
