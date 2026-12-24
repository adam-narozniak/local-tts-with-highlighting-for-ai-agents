# Contributing to Local TTS with Highlighting for AI Agents

Thank you for your interest in contributing. Bug reports, agent integration
fixes, test improvements, documentation updates and pull requests are welcome.

Please note that this project follows a [Code of Conduct](CODE_OF_CONDUCT.md).
If you find a security vulnerability, do not open a public issue—follow the
[Security Policy](SECURITY.md) instead.

## Prerequisites

- Apple silicon Mac running macOS 15 or later
- Xcode 26 with Swift 6.2 or newer
- Node.js 22.12 or newer and npm

## Local development and testing

```sh
# Fast Swift tests (no Accessibility permission or live speech required)
swift test

# Build the packaged app and run full Swift + Kokoro tests
scripts/build.sh
scripts/test.sh

# Render synthetic UI previews under output/
scripts/preview.sh
```

See [README.md](README.md) for signing identity setup, live Accessibility tests
and additional test filters, and [DESIGN.md](DESIGN.md) for architecture and
privacy invariants.

## Guidelines

- Develop on topic branches; do not commit directly to `main`.
- Keep Accessibility and host-app specifics in `Sources/ChatGPTAccess/` and
  source mapping in `Sources/ReaderCore/` using UTF-16 offsets.
- Test with sanitized synthetic fixtures. Never include live conversation text,
  real user screenshots, `.signing-identity`, build products, downloaded model
  weights or credentials in commits, logs or issues.
- Preserve pinned model/dependency hashes, Kokoro graph corrections, the V2-A
  word aligner, telemetry opt-out and third-party notices when modifying speech.
- Update `README.md` and `DESIGN.md` when setup, data access, build or
  verification procedures change.

## Licensing

By contributing to this repository, you agree that your original contributions
will be licensed under [GPL-3.0-or-later](LICENSE) (see [COPYRIGHT.txt](COPYRIGHT.txt)).
