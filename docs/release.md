# macOS release and distribution

Local TTS for AI Agents is distributed outside the Mac App Store using Apple
**Developer ID Application** signing, **Hardened Runtime**, and **Apple
Notarization**. The app cannot use the Mac App Store sandbox because it relies
on macOS Accessibility APIs, per-process event taps, `JavaRuntimeSupport`
cursor handling, a bundled Node.js speech helper, and GPL-3.0-or-later
licensing.

## One-time maintainer setup

Perform these steps once on the Apple silicon Mac used for releases. Keep all
private keys, `.p8` files, and `.signing-identity` out of Git.

### 1. Create a Developer ID Application certificate

1. Open **Xcode → Settings → Accounts** and select your Apple Developer team.
2. Click **Manage Certificates… → + → Developer ID Application**.
3. Verify it appears in Keychain:
   ```sh
   security find-identity -v -p codesigning
   ```

### 2. Store Apple Notarization credentials

Create an App Store Connect API Key (**App Store Connect → Users and Access →
Integrations → App Store Connect API → Team Keys**, role *Developer* or
*App Manager*), download the `.p8` file once, and store it in Keychain:

```sh
xcrun notarytool store-credentials "local-tts-notary" \
  --key /path/to/AuthKey_XXXXXXXXXX.p8 \
  --key-id XXXXXXXXXX \
  --issuer XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX
```

(Alternatively, pass `--apple-id`, `--team-id`, and an app-specific `--password`.)

### 3. Generate the Sparkle EdDSA signing key

Run `swift package resolve` so SwiftPM fetches Sparkle's CLI tools, then
generate an Ed25519 key pair (the private key is saved in your macOS login
Keychain):

```sh
.build/artifacts/sparkle/Sparkle/bin/generate_keys
```

Copy the printed `SUPublicEDKey` value into `Resources/Info.plist`. Back up the
private key securely (`.build/artifacts/sparkle/Sparkle/bin/generate_keys -x <backup-file>`,
stored outside the repo in a password manager) so future machines can sign
compatible updates.

### 4. Create the Homebrew Cask tap repository

Create a public GitHub repository named `adam-narozniak/homebrew-tap` with a
`Casks/` directory. Users can then install and update with:

```sh
brew install --cask adam-narozniak/tap/local-tts
```

## Publishing a release

1. Update `CFBundleShortVersionString` (for example `0.2.0`) and increment
   `CFBundleVersion` (for example `1` → `2`) in `Resources/Info.plist`, and
   update `CHANGELOG.md`.
2. Commit the version bump and changelog, merge to `main`, and tag the release
   after testing (for example `v0.2.0`).
3. Build, verify, notarize, and package the release:
   ```sh
   scripts/release.sh
   ```
   For a local dry run before credentials are configured:
   ```sh
   scripts/release.sh --skip-notarize
   ```
4. Inspect `dist/release-v<version>/`:
   - `Local-TTS-<version>-arm64.dmg` — signed, notarized, stapled installer
   - `appcast.xml` — Sparkle 2 feed with EdDSA signature
   - `SHA256SUMS.txt` — DMG SHA-256 digest
   - `Casks/local-tts.rb` — updated Homebrew Cask formula
5. Smoke-test on a real Mac:
   - Mount `Local-TTS-<version>-arm64.dmg`, drag **Local TTS.app** to
     `/Applications`, launch it, grant Accessibility once, verify speech and
     highlighting in ChatGPT, Antigravity and Hermes Agent, and verify
     **Settings → About** shows the version, license links, and update opt-out
     toggle.
6. Create the GitHub Release for tag `v<version>` and attach
   `Local-TTS-<version>-arm64.dmg`, `appcast.xml`, and `SHA256SUMS.txt`:
   ```sh
   gh release create "v<version>" \
     "dist/release-v<version>/Local-TTS-<version>-arm64.dmg" \
     "dist/release-v<version>/appcast.xml" \
     "dist/release-v<version>/SHA256SUMS.txt" \
     --title "v<version>" \
     --generate-notes
   ```
7. Copy `dist/release-v<version>/Casks/local-tts.rb` into
   `adam-narozniak/homebrew-tap`, commit, and push.

## Auto-updates and privacy

- Sparkle fetches `releases/latest/download/appcast.xml` over HTTPS and verifies
  every update download against the bundled Ed25519 `SUPublicEDKey` and macOS
  code signature.
- `SUEnableSystemProfiling` is `false` (no system hardware/OS telemetry profile
  is sent).
- Scheduled background checks use Sparkle's gentle reminders so updates never
  steal focus from ChatGPT, Antigravity or Hermes Agent; available updates
  appear in the waveform menu and **Settings → About**.
- Users can disable automatic update checks in **Settings → About**. Speech
  generation and chat highlighting always stay 100% offline.
