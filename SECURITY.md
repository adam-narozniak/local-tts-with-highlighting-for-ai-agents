# Security Policy

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues.

Instead, report them privately using
[GitHub Private Vulnerability Reporting](https://github.com/adam-narozniak/local-tts-with-highlighting-for-ai-agents/security/advisories/new)
(also available via **Security → Advisories → Report a vulnerability** in this
repository).

Please include as much of the following as you can:

- macOS version, target app name and version, and commit SHA
- Clear reproduction steps or a minimal proof of concept
- Expected impact and any suggested mitigation

Use synthetic text rather than private conversation content.

## Scope

Security reports are especially welcome for issues affecting:

- macOS Accessibility permission scope or unintended reads outside target apps
- Event tap, scroll forwarding or global shortcut handling
- Kokoro child-process isolation, pipe framing or unintended network requests
- Build-time asset integrity (`Kokoro/model.json`, `Kokoro/assets.mjs`,
  `Kokoro/build.sh` SHA-256 checks)
- Leaks of conversation text or generated audio to disk, logs or external hosts

## Response Expectations

We aim to acknowledge private reports within a few days, investigate the root
cause, and coordinate disclosure once a fix is ready.
