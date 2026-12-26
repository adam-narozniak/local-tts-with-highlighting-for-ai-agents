# Local TTS with Highlighting for AI Agents

[![License: GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg)](LICENSE)

Listen to offline local speech with synchronized sentence and word
highlighting inside AI agent desktop apps on macOS. Local TTS adds Play beside
messages, highlights each sentence and word, and shows controls over the
chat header. Click the waveform in the menu bar for reading commands,
Settings and Quit. There is no separate reader window.

## Supported apps

| macOS app | Conversations | Verification |
| --- | --- | --- |
| ChatGPT (Codex) | Main chat and side tab | 26.1215.40051 |
| Antigravity | Main and side chat | 2.42.0 |
| Hermes Agent | Direct messages, split chats and group rooms | 1.1.0 |
| Claude Desktop | Chat and Code | Chat tested on 20.3155.1. Code has fixture coverage only. |
| OpenCode Desktop | Session prompts and replies | 2.6.4 |
| Devin Desktop | Chat prompts and replies | Devin Local tested on 3.18.13. Split chats have fixture coverage. |
| T3 Code (Beta) | Thread prompts and replies | Synthetic thread in the 0.1.18 desktop app. |
| Cursor | Agent chat prompts and replies | Synthetic messages in 2.4.21 and Electron fixtures. |
| Visual Studio Code | Integrated Chat and Chat Editor | Imported sessions and an offline streaming participant in 1.148.0. |
| Kiro IDE | Session prompts and replies | Kiro Free on 1.7.76 and offline renderer fixtures. |
| Xcode | Coding Assistant editor conversations | Xcode 27.3 with an offline test agent in an empty workspace. |

Looking for the browser extension? See
[Local TTS with Highlighting for Chrome](https://github.com/adam-narozniak/local-tts-with-highlighting).

## Getting started

Use an Apple silicon Mac with macOS 15 or later.

### Install

- **Download DMG**: Grab the latest notarized `Local-TTS-<version>-arm64.dmg`
  from [GitHub Releases](https://github.com/adam-narozniak/local-tts-with-highlighting-for-ai-agents/releases),
  open it, and drag **Local TTS** into **Applications**.
- **Homebrew Cask**:
  ```sh
  brew install --cask adam-narozniak/tap/local-tts
  ```
- **From source**: See [Build and install](#build-and-install) below.

Launch **Local TTS** from your Applications folder and open a conversation in
a [supported app](#supported-apps).

1. On first launch (or from the waveform menu's **Open Accessibility Settings…**
   item), Local TTS opens **System Settings → Privacy & Security →
   Accessibility** and docks a compact floating card beside it. Drag the
   **Local TTS** icon straight from that card into the Accessibility list—no
   Finder needed. If an older build left a stale entry whose switch looks on but
   doesn't connect, click **Already enabled? Reset old entry**, then drag the
   icon in again.
2. Click Play beside a message or choose **Read latest reply** from the
   waveform menu. For a passage, select text within one message and choose
   **Read selection**.
3. The light player sits at the top center of the conversation. It shows
   elapsed time, estimated total time, and current and total words. Use
   **−** and **+** beside the speed to adjust it. **Follow** toggles automatic
   scrolling. The waveform menu also offers previous and next sentence.
4. Move the pointer over a word in the passage. The cursor changes to
   the macOS pointing hand and stays steady as you move between words
  on a line or rest on a word between sentences. Click a word to start
  reading there, even while paused.
   With **Read conversation**, you can jump between included
   messages. With **Read selection**, clicks stay inside the selection.
   Dragging still selects text. The reader speaks visible link labels and
   leaves clicks on links to the chat app.

In ChatGPT, Antigravity and Hermes Agent you can read the main chat and a
visible side or split-view chat. Click Play in either pane, even when the other
pane has keyboard focus.
Only one reading plays at a time. Highlights, the player, click-to-seek and
Follow stay in the pane you chose. Closing a side chat stops its reading
and leaves a main-chat reading alone. **Read latest reply** and **Read
conversation** use the focused pane, falling back to the main chat when
focus is unclear. **Read selection** uses the pane containing the selection.

Play sits beside the first line of each message, in one column per pane
for both speakers. In Antigravity and Hermes Agent, Play scrolls out of view
with that line in both the main chat and split-view panes. Scroll back to the
opening or use **Read latest reply** from the waveform menu. In a ChatGPT side
chat, Play can also appear beside the last line when the opening is above
the viewport. It still reads from the beginning. In a regular window the
28-point circle has a 36-point click target. In a narrow chat the button
fits the available margin. In a 16-point margin the click target
is 15 points wide and 30 points tall. If neither end of a reply is visible
or the margin is too narrow, use the waveform menu.

Scrolling away from the spoken line temporarily suspends Follow. Speech
continues and the highlight hides when the word leaves the conversation
area. Scroll back to the word or turn Follow on in the player to resume
following. Scrolling does not change the saved preference. By default
the reader applies a translucent tint over the original word, preserving
the original font, weight and baseline during playback and scrolling.

Each bullet or numbered item starts a new paragraph. A bold label and
the text that follows it are read together. Selections can span items
without speaking the list markers.

## Settings

Open **Settings…** from the waveform menu. Changes are saved on this Mac.

- **Reading** offers 28 US and UK English Kokoro voices and the Mac's
  installed voices. Heart is the default. Playback speed runs from 0.60×
  to 5.00×. The speed buttons and optional speed shortcuts share a step of
  0.05× by default. Above 2.00×, Mac voices prepare each passage in memory
  so the audio and word highlights can speed up together. A voice that
  cannot supply timed audio uses direct speech up to 2.00× for that passage.
  For Kokoro voices, **Shorten pauses between sentences**
  reduces quiet time at the edges of each speech clip, including list items.
  It starts off. Changing it leaves the current clip playing and applies
  to the next one. **Code blocks** defaults to **Skip code**. Speech and
  highlighting resume at the next paragraph. You can also choose **Stop at
  code** or **Read code**. Upgrades keep your saved choice. Choose which
  speakers to include in **Read conversation**. Direct Play works for either
  speaker.
- **Highlighting** lets you change sentence and word tints, add a frame
  and preview the result. **Use custom word text color** is off by default.
  This option redraws the spoken word, which can affect its alignment.
  Scrolling, wrapped words and uncertain positions always use a tint.
  Upgrades preserve saved colors and the frame preference.
- **Tables** lets you announce table dimensions, announce row numbers and
  repeat column names per row. All three are off initially. Changes apply
  when starting the next reading. Select only part of a table to read that
  text literally.
- **Shortcuts** starts with keyboard shortcuts disabled and no keys
  assigned. Click **Record**, press a key with Command, Option or Control,
  then enable keyboard shortcuts. Escape cancels recording. Clear a binding with
  the adjacent ×. **Jump to word** defaults to **Single click** independently
  of keyboard shortcuts. You can choose Option-click, Command-click,
  Shift-click or Off. Upgrades keep explicitly saved choices.
- **About** shows the installed version, license and provenance links, and
  software update controls. Signed releases check GitHub for EdDSA-signed
  updates automatically and show a gentle menu item when a new version is
  ready without interrupting your chat. You can turn off **Check for updates
  automatically** at any time, or opt in to **Download updates automatically**.
  Speech generation always runs 100% offline on this Mac.

All supported apps share your settings. When you switch between them,
the previous reading stops and the controls move
to the new chat. Switching to another kind of app hides the overlays while
audio continues. The waveform menu remembers the last chat app.

Speech generation works offline after installation (and turning off automatic
update checks in **Settings → About** disables all network requests). Enabled
shortcuts are registered while a supported chat app is frontmost or a reading
is active. If another app owns a shortcut, change the assignment. Quit from
the waveform menu to remove all controls.

## Scope and limitations

Local TTS uses macOS Accessibility and nonactivating overlays. It can
read only turns exposed by the current window. Playback can follow appended
text within a streaming reply. Switching to a new conversation stops the
previous reading when detected.

In Claude Desktop, use the English interface. Chat uses the hidden “You said”
and “Claude responded” headings to find the visible prompt and reply. Code
support is experimental. Only messages loaded in the transcript are available.
Drafts, the history sidebar, tool cards and math markup are excluded.

In OpenCode Desktop, Local TTS reads prompts and replies loaded in the
session timeline. In long sessions, scroll to an older message to load it
before pressing Play. Tool activity, thinking, sidebar entries and drafts
are excluded.

In Devin Desktop, open a chat in the English interface. Local TTS reads
prompts and replies in the message history. It skips tool output, drafts,
editor files and unrelated embedded views.

In T3 Code, open a thread and scroll to the messages you want to hear.
T3 can unload rows in long conversations. Local TTS uses the messages
currently available through Accessibility. The sidebar, tool activity
and draft are excluded.

In Cursor, open a conversation in the Agent pane or editor. Local TTS
uses the prompts and replies loaded in the chat. It skips editable inputs,
tool panels, thinking and diffs. Click a prompt to edit it in Cursor.
Use its Play button for speech. Close floating Quick Chat to resume
using the main conversation.

In VS Code, open the Chat view or a Chat Editor. Each pane has separate
playback. Scroll to older messages to load them. Clickable prompts stay
editable. Tools, thinking, files, unsent drafts and code blocks rendered
as embedded Monaco editors are excluded. Inline code remains readable.

In Kiro, open the agent chat. The reply's Play button sits beside the
Kiro label. Scroll back to the label if it has moved out of view. The
reader skips reasoning, tool panels, attachments, checkpoints and usage
details. Kiro can unload offscreen code. Stop at Code still recognizes
the boundary. Scroll the block into view to hear it with Read Code.

In Xcode 27.3, open a conversation in the Coding Assistant editor.
Local TTS reads the loaded transcript. Scroll back to load earlier turns.
Select text in one paragraph for Read Selection. Xcode exposes code cards
and table headings as buttons, so their labels can be spoken but lack
word highlights. Clicking them still operates Xcode.

In Antigravity, Local TTS recognizes the English speaker labels “You said”
and “Agent said” in both conversations. It reads visible inline link
captions and leaves their clicks to Antigravity. Sidebar entries, file
viewers, composer text, embedded web apps, math markup and feedback controls
are excluded. The code setting applies to code blocks exposed as message text.

In ChatGPT, Local TTS reads the visible captions of inline file links, including
multiple files on one line. Clicking a caption still opens it in ChatGPT.

In Hermes Agent, Local TTS reads both 1-on-1 conversations (including split-view
panes and Classic or Portal layouts) and multi-agent group chat rooms. Thinking
disclosures, tool call groups and outputs, error cards, status indicators,
timestamps, branch pickers, action buttons, composer drafts, hidden tabs,
embedded web views and MathML markup are excluded. Markdown code blocks and user
code fences follow the **Code blocks** setting, while prose fences are read as
prose. When Hermes pins the current user prompt at the top of the viewport, Play
tracks the pinned prompt separately from scrolling replies and hides any
assistant button that would collide with it. Clicking an editable user prompt
still opens Hermes's inline editor; use Play beside the prompt to read it
without entering edit mode.

Local TTS requests detailed text layout from supported apps using your
existing Accessibility permission. The first highlights can take a couple of
seconds to appear while the chat prepares the word positions. Local TTS keeps
the request active across app switches. Quitting Local TTS restores the
previous setting if Local TTS enabled it.

Numbered and bulleted lists use the word positions reported by the chat,
including after a bold label and on wrapped lines. Older interfaces and
standalone link buttons without word positions can still use Core Text
estimates and may drift with unusual zoom or styling. During scrolling,
the reader checks positions in time with the display and moves the side
buttons, word and sentence together. It tracks one text position for the
column, including when a message passes the top edge. Smooth pixel input
is sampled later in the refresh than discrete wheel notches. Both work
with playback stopped. Scrolling over a Play or Pause button keeps the
pointer in place and preserves fractional wheel notches. When you pull
past the bottom, the reader estimates the bounce from precise scroll input
if it can confirm the end of the conversation.
The top edge and older interfaces without that boundary use the reported
text positions. Buttons and highlights can briefly lead or trail the text
when the chat delays its Accessibility updates. Auto-follow relies on its
scroll-to-visible action. If ChatGPT counts a word behind the composer as
visible, Follow can reveal it by scrolling to a nearby line. At the end
of a reply it can use the opening of the next message in the same pane
to bring the current word into view. This does not start reading the next
message. The header strip may overlap a long title.
Changes to any supported app’s interface or language can affect discovery.

The versions above were checked on macOS 26.6.2. Older ChatGPT versions
with explicit accessible speaker labels have
fixture coverage only. Browser tabs and other apps are outside the scope of this
reader.

## Build and install

Use Xcode 26 with Swift 6.2 or newer, Node 22.12 or newer and npm.
For repeated installs, select one Apple Development certificate and save
its SHA-1 fingerprint locally before the first build.

```sh
security find-identity -v -p codesigning
# Replace the example with the fingerprint printed for your development identity.
printf '%s\n' 'YOUR_DEVELOPMENT_CERTIFICATE_SHA1' > .signing-identity
scripts/install.sh
```

The optional `.signing-identity` file is ignored by Git. The environment
variable `SIGNING_IDENTITY` overrides it. Without a certificate the build uses
an ad-hoc signature, which changes when the binary changes. If Accessibility
is enabled but the app cannot connect after a signing change, remove the
stale **Local TTS** entry from Accessibility and add the installed copy
again. Only grant access to the build you intend to run.

`scripts/build.sh` produces `dist/Local TTS.app`. The first build fetches
pinned dependencies, Sparkle, the model and a standalone runtime, verifies
the retained notice hashes, and signs nested binaries bottom-up. Plan for about
500 MiB for the app and additional space for the build cache. Quit a running
copy before using `scripts/install.sh` to update `~/Applications/Local TTS.app`.
The installed app includes the complete offline speech runtime.

To build, audit, notarize, and package a public `.dmg`, Sparkle `appcast.xml`,
and Homebrew Cask formula, see [docs/release.md](docs/release.md) and run
`scripts/release.sh` (or `scripts/release.sh --skip-notarize` for a local dry run).

## Development

- `swift test` runs the fast suites without requiring permission or speech.
  On a Mac with a desktop session, the suite places synthetic panels beyond
  the attached displays and samples their positions and opacity through
  WindowServer. It checks the first words, continuous scrolling through a
  word change and reversal, resizing, dismissal and immediate reopening.
  Run that check alone with
  `swift test --filter chatOverlaysStayAlignedFromFirstFrameUntilDismissal`.
  Run `swift test --filter scrollingHighlight` to simulate movement during
  a measurement, clipping, and rewrapping. These tests read only their own
  window metadata and capture no screen pixels.
- `swift test --filter 'desktopCode|playbackMapping|follow'` checks code
  toolbar changes on scroll, mapping across refreshes, streaming tables
  and Follow behavior near the composer and the end of a reply.
- `swift test --filter 'readingContinuityModel|unchangedWords|repeatedText|unchangedRawText'`
  checks ordered sequences of partial captures and recovery. The fixtures
  vary code and table roles, repeated words, truncation, edits, pane focus
  and scrolling. They compare speech, highlight ranges and seek offsets
  against independently chosen word occurrences.
- `swift test --filter 'wheelAnimation|wheelCorrection|scrollSample|directMotion'`
  replays a wheel burst against a moving text reference, checks stops and
  reversals, and checks the time left to draw at 60–240 Hz. The movement
  replay models a delayed position update with synthetic text.
- `swift test --filter 'messageButtonsFollowWheelMotion|buttonScroll'`
  checks Play, Pause, Resume, click targets and markers against 48 samples
  of relative text movement from a physical wheel. It feeds the recorded
  times to the motion calculation and checks offscreen panel positions.
  Separate input tests check the destination window and pointer position
  across display offsets, fractional notches and trackpad momentum without
  sending scroll events to other apps.
- `swift test --filter 'scrollingColumn|scrollingSingleLong|messageMovementStarts|playPauseAndResume'`
  checks the shared column as messages enter and leave view, a long reply,
  movement without wheel input and the stationary Play/Pause target.
- `swift test --filter bottomBounce` compares the button and highlight
  windows with 23 recorded text positions using a reconstructed flick.
  It also checks the composer boundary, holding, release, reversal and
  repeated gestures.
- `scripts/build.sh && scripts/test.sh` also exercises muted speech, the
  packaged inference helper, word alignment and model graph corrections.
  It verifies that playback and highlighting continue past standalone
  separators between link labels and into the following sentence.
  It also checks playback time, highlight order and seeking at 5.00×
  with Kokoro and the default US English Mac voice.
  The Swift tests run serially so speech setup leaves cursor timing checks
  uninterrupted.
  An isolated AppKit pass presses the centers, edges and corners of
  all three button sizes and releases outside the target. It uses an
  offscreen panel.
- `LOCAL_TTS_LIVE_TEST=1 scripts/test.sh` adds a read-only test with a
  visible message in the frontmost supported chat. To target a specific app
  directly, set `LOCAL_TTS_LIVE_APP=com.anthropic.claudefordesktop`,
  `LOCAL_TTS_LIVE_APP=ai.opencode.desktop`,
  `LOCAL_TTS_LIVE_APP=com.exafunction.windsurf`,
  `LOCAL_TTS_LIVE_APP=com.google.antigravity` or
  `LOCAL_TTS_LIVE_APP=com.nousresearch.hermes-bundled` (or
  `com.nousresearch.hermes` for unbundled builds) as well.
  The test runner needs Accessibility. It checks
  word and sentence alignment and the shared Play margin using the same
  position queries as scrolling. It leaves the chat and selection in place.
- `LOCAL_TTS_LIVE_CONTINUITY=1 swift test --filter liveHighlightContinuity`
  **scrolls the main ChatGPT conversation**. With Accessibility enabled,
  leave ChatGPT in front on a completed assistant reply with code and
  several screens of prose. The test seeks silently through every spoken
  word, refreshing every 35 words and after Follow scrolls. It checks
  source offsets, word/sentence overlap and seek targets at word centers,
  including that links stay with ChatGPT. It reports counts and failing indices only and
  leaves the chat at the end of the reply. To test the boundary before a
  later message, use `LOCAL_TTS_LIVE_CONTINUITY=earlier-main` or
  `LOCAL_TTS_LIVE_CONTINUITY=earlier-side` with the same command. These
  modes scroll the selected pane through its second-to-last assistant
  reply. Choose a long reply followed by a short exchange and leave
  the last two replies loaded. For the side check, open one side chat.
- To check side chats, open a populated side tab or split pane and leave a Play
  target visible in each pane. Run
  `LOCAL_TTS_LIVE_APP=com.google.antigravity LOCAL_TTS_LIVE_SIDE_CHAT=1 swift test --filter liveSideChat`.
  For ChatGPT use `LOCAL_TTS_LIVE_APP=com.openai.codex`; for Hermes Agent use
  `LOCAL_TTS_LIVE_APP=com.nousresearch.hermes-bundled`.
  This checks pane identity across two scans, separate button columns,
  button hit areas and rejection of clicks in the other pane.
- To check that Play leaves with the opening line, run
  `swift test --filter 'antigravityPlayScrollsOut|hermesPlayScrollsOut'`. For a
  live check, leave the last line of a long reply visible in each Antigravity or
  Hermes pane with its opening scrolled off the top. Run
  `LOCAL_TTS_LIVE_APP=com.google.antigravity LOCAL_TTS_LIVE_CLIPPED=1 swift test --filter liveAntigravityClippedReplies`
  (or set `LOCAL_TTS_LIVE_APP=com.nousresearch.hermes-bundled` for Hermes Agent).
- For a stricter check, show a stationary prompt and reply with wrapped
  lines, bold text and links. Keep the chat frontmost with the start of
  a message visible so the renderer can report its Play anchor. Run
  `LOCAL_TTS_LIVE_WORDS=1 swift test --filter livePlainTextWordTargets`.
  The test checks up to 90 visible words per message with a Play anchor.
  Each word must overlap its sentence. Ordinary word centers must seek to
  the correct word. Link words must leave the click to the host app.
  The same `LOCAL_TTS_LIVE_APP` option applies. The test briefly requests
  detailed text layout for that process and restores its previous setting.
- `scripts/preview.sh` renders the controls, settings, synthetic exchanges
  and side chats across supported apps, the pointing hand, a wrapped
  bullet, a numbered list and inline formatting under `output/` without capturing the screen.
- `LOCAL_TTS_MENU_PREVIEW=1 scripts/preview.sh` also briefly opens a test
  status item and captures only its own native menu in `output/Menu.png`
  and `output/MenuPlayback.png`. Leave the menu open until it closes itself.
  The test checks that main-actor tasks can run while the menu is open.

## Support, contributing and license

Open a [GitHub issue](https://github.com/adam-narozniak/local-tts-with-highlighting-for-ai-agents/issues)
with your macOS version, app version and steps to reproduce the problem. Use
a short invented example instead of private conversation text, and review
screenshots before posting them publicly. For security vulnerabilities,
report privately using the [security policy](SECURITY.md).

Bug reports, agent integration improvements and pull requests are welcome;
see [CONTRIBUTING.md](CONTRIBUTING.md), [CHANGELOG.md](CHANGELOG.md) and the
[architecture and privacy notes](DESIGN.md). See [Kokoro/README.md](Kokoro/README.md)
for speech provenance and build details.

Original work and the bundled V2-A word aligner weights use
[GPL-3.0-or-later](LICENSE). See [COPYRIGHT.txt](COPYRIGHT.txt),
[docs/licensing.md](docs/licensing.md),
[docs/espeak-provenance.md](docs/espeak-provenance.md),
[docs/word-aligner.md](docs/word-aligner.md), and
[Kokoro/licenses/SOURCE.txt](Kokoro/licenses/SOURCE.txt).
Public macOS releases are signed with Apple Developer ID, notarized, and
documented in [docs/release.md](docs/release.md).
