# Changelog

All notable changes to **Local TTS with Highlighting for AI Agents** are
documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.1] - 2026-12-26

### Added

- **Floating Drag-to-Accessibility setup window**: When Accessibility permission
  is not yet granted, Local TTS opens **System Settings → Privacy & Security →
  Accessibility** and docks a compact native translucent companion card flush
  beside System Settings (automatically matching the active monitor and choosing
  the right or left edge).
- **Direct icon dragging (no Finder needed)**: Drag the **Local TTS** icon
  straight out of the floating card into the Accessibility list with an animated
  directional glide cue pointing toward System Settings; includes a one-click
  **Already enabled? Reset old entry** helper for stale signing certificates and
  closes automatically once permission is granted.

## [0.2.0] - 2026-12-26

### Added

- **Hermes Agent desktop app support** (`com.nousresearch.hermes-bundled` and
  `com.nousresearch.hermes`):
  - Full discovery, Play buttons, synchronized sentence and word highlighting,
    click-to-seek, Follow auto-scrolling, selection reading, and streaming
    detection for 1-on-1 conversations (Classic and Portal layouts, including
    split-view panes) and multi-agent group chat rooms (`AXApplicationLog`).
  - Stable turn tracking across Chromium Accessibility tree flattening and
    `[content-visibility:auto]` virtualization.
  - Sticky user-prompt support: pinned prompt buttons stay aligned without
    colliding with scrolling replies, floating sticky bubbles do not freeze
    wheel-motion prediction or get painted over by assistant highlights, and
    clicking an editable user prompt still opens Hermes's inline editor.
  - Clean speech exclusions for thinking disclosures and reasoning scratchpads
    (while keeping ordinary blockquotes), tool groups and outputs, error and
    status cards, timestamps, branch pickers, hover action bars, inline edit
    composers, hidden tabs, embedded web views, and KaTeX MathML.
  - Code-block policy support (`Skip code`, `Stop at code`, `Read code`) for
    Hermes Markdown code blocks and user code fences while reading prose fences
    as prose.
- Added [CHANGELOG.md](CHANGELOG.md) and sanitized Hermes unit, focus, overlay,
  live Accessibility, and UI preview tests.

### Changed

- Updated macOS Accessibility usage description (`NSAccessibilityUsageDescription`),
  in-app copy, `README.md`, `DESIGN.md`, and `docs/release.md` to include
  Hermes Agent alongside ChatGPT (Codex) and Antigravity.

## [0.1.0] - 2026-12-24

### Added

- Initial notarized macOS release for Apple silicon (macOS 15 or later)
  supporting ChatGPT (Codex) and Antigravity (main and side chats).
- 100% offline speech synthesis powered by bundled Kokoro-82M (28 US & UK
  English voices) and installed macOS voices, playback speed from 0.60× to
  5.00×, and optional shortened pauses between sentences.
- Synchronized sentence and word highlighting with click-to-seek powered by
  the bundled V2-A word aligner, nonactivating Play buttons and header player,
  auto-follow scrolling, code-block and table options, custom highlight colors,
  and opt-in global shortcuts.
- Developer ID signing, Hardened Runtime, Apple Notarization, Sparkle 2
  Ed25519-signed automatic updates (opt-out in **Settings → About**), DMG
  installer, and Homebrew Cask distribution.

[0.2.1]: https://github.com/adam-narozniak/local-tts-with-highlighting-for-ai-agents/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/adam-narozniak/local-tts-with-highlighting-for-ai-agents/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/adam-narozniak/local-tts-with-highlighting-for-ai-agents/releases/tag/v0.1.0
