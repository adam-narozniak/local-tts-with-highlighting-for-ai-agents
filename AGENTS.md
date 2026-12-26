# Local TTS with Highlighting for AI Agents

- Develop on topic branches. Never commit directly on main or force-push.
- Keep the macOS app a menu bar accessory for supported AI agent apps
  (currently ChatGPT/Codex, Antigravity and Hermes Agent). Never mirror
  conversation text in a reader window. Controls must leave the active chat
  focused and never cross between processes.
- Keep Accessibility details in ChatGPTAccess and source mapping in
  ReaderCore. Use UTF-16 offsets throughout. Test with sanitized fixtures.
- Keep the installed app offline. Preserve pinned model hashes, the graph
  correction, word aligner, telemetry opt-out and licenses when changing speech.
- Run swift test for fast checks and scripts/build.sh followed by
  scripts/test.sh for the packaged app. Use scripts/preview.sh for UI
  changes. Never save live conversation text in logs, screenshots or tests.
- Keep the local signing identity stable. Never commit .signing-identity,
  build products, downloaded weights, credentials or private diagnostics.
- Update README.md and DESIGN.md when setup, data access, build or
  verification procedures change.
