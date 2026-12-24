#!/bin/bash
# Build, test, notarize, and package a public macOS release of Local TTS.
set -euo pipefail
cd "$(dirname "$0")/.."

skip_notarize=0
skip_tests=0
notary_profile="${NOTARY_PROFILE:-local-tts-notary}"
identity="${SIGNING_IDENTITY:-}"
sparkle_account="${SPARKLE_ACCOUNT:-}"

usage() {
    cat <<'EOF'
Usage: scripts/release.sh [options]

Options:
  --sign <identity>          Code signing identity (Developer ID Application)
  --notary-profile <name>    notarytool Keychain profile (default: local-tts-notary)
  --sparkle-account <name>   Optional Sparkle Keychain account name
  --skip-notarize            Dry run: build hardened app, audit, create DMG & Cask without notarizing
  --skip-tests               Skip scripts/test.sh (not recommended for real releases)
  -h, --help                 Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --sign) identity=$2; shift 2 ;;
        --notary-profile) notary_profile=$2; shift 2 ;;
        --sparkle-account) sparkle_account=$2; shift 2 ;;
        --skip-notarize) skip_notarize=1; shift ;;
        --skip-tests) skip_tests=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [[ $(uname -sm) != "Darwin arm64" ]]; then
    echo "Release builds must run on an Apple silicon Mac." >&2
    exit 1
fi

if [[ -z "$identity" && -f .signing-identity ]]; then
    identity=$(cat .signing-identity)
fi

if [[ "$skip_notarize" == 0 ]]; then
    if [[ -z "$identity" ]]; then
        identity=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application:/ {print $2; exit}')
    fi
    if [[ -z "$identity" ]]; then
        echo "No Developer ID Application certificate found. Create one in Xcode -> Settings -> Accounts -> Manage Certificates, or pass --sign." >&2
        exit 1
    fi
    if ! security find-identity -v -p codesigning | grep -F "$identity" | grep -Fq "Developer ID Application"; then
        echo "Release signing requires a Developer ID Application certificate (got: $identity)." >&2
        exit 1
    fi
else
    if [[ -z "$identity" ]]; then
        identity=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application:/ {print $2; exit}')
    fi
    if [[ -z "$identity" ]]; then
        identity=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development:/ {print $2; exit}')
    fi
fi

version="${APP_VERSION:-$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)}"
build="${APP_BUILD:-$(plutil -extract CFBundleVersion raw Resources/Info.plist)}"
app="$PWD/dist/Local TTS.app"
out_dir="$PWD/dist/release-v${version}"
dmg_name="Local-TTS-${version}-arm64.dmg"
dmg="$out_dir/$dmg_name"
stage="$PWD/dist/dmg-stage"
app_zip="$PWD/dist/Local-TTS-${version}-app-notary.zip"

hardened=1
if [[ "$skip_notarize" == 1 && ( -z "$identity" || "$identity" == "-" ) ]]; then
    hardened=0
    echo "Dry run without a signing certificate: skipping Hardened Runtime." >&2
fi

echo "==> Building Local TTS $version ($build)"
if [[ "$skip_notarize" == 0 ]]; then
    SIGNING_IDENTITY="$identity" HARDENED_RUNTIME=1 SIGN_TIMESTAMP=1 scripts/build.sh
else
    SIGNING_IDENTITY="${identity:-}" HARDENED_RUNTIME="$hardened" scripts/build.sh
fi

echo "==> Auditing packaged app bundle"
audit_args=(--app "$app")
if [[ "$hardened" == 1 ]]; then
    audit_args+=(--require-hardened)
fi
if [[ "$skip_notarize" == 0 ]]; then
    audit_args+=(--require-updater-key)
fi
node scripts/audit-release.mjs "${audit_args[@]}"

if [[ "$skip_tests" == 0 ]]; then
    echo "==> Running full packaged test suite against signed app"
    scripts/test.sh
fi

if [[ "$skip_notarize" == 0 ]]; then
    echo "==> Notarizing Local TTS.app"
    rm -f "$app_zip"
    ditto -c -k --keepParent "$app" "$app_zip"
    xcrun notarytool submit "$app_zip" --keychain-profile "$notary_profile" --wait
    rm -f "$app_zip"
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl -a -vvv -t exec "$app"
fi

echo "==> Packaging $dmg_name"
rm -rf "$stage" "$out_dir"
mkdir -p "$stage" "$out_dir"
ditto "$app" "$stage/Local TTS.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "Local TTS $version" -srcfolder "$stage" -ov -format ULFO "$dmg"
rm -rf "$stage"

ed_signature=""
if [[ "$skip_notarize" == 0 ]]; then
    echo "==> Signing and notarizing $dmg_name"
    codesign --force --sign "$identity" --timestamp "$dmg"
    xcrun notarytool submit "$dmg" --keychain-profile "$notary_profile" --wait
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
    spctl -a -vvv -t open --context context:primary-signature "$dmg"

    sign_update=".build/artifacts/sparkle/Sparkle/bin/sign_update"
    if [[ ! -x "$sign_update" ]]; then
        echo "Sparkle sign_update binary not found at $sign_update" >&2
        exit 1
    fi
    sign_cmd=("$sign_update" -p)
    if [[ -n "$sparkle_account" ]]; then
        sign_cmd+=(--account "$sparkle_account")
    fi
    sign_cmd+=("$dmg")
    ed_signature=$("${sign_cmd[@]}")
fi

echo "==> Generating release metadata (SHA256SUMS.txt, appcast.xml, Casks/local-tts.rb)"
meta_args=(--dmg "$dmg" --version "$version" --build "$build" --out-dir "$out_dir")
if [[ -n "$ed_signature" ]]; then
    meta_args+=(--ed-signature "$ed_signature")
fi
node scripts/generate-release-metadata.mjs "${meta_args[@]}"

echo ""
echo "Release artifacts ready in: $out_dir"
ls -lh "$out_dir"
