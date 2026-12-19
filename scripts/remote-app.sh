#!/usr/bin/env bash
# AXe Remote, the Mac app, as a release ships it. Every axe release ships the app with that axe inside,
# so the release workflow runs these after it has staged and verified axe itself.
#
#   scripts/remote-app.sh check-update-key [--private]
#   scripts/remote-app.sh package --stage-dir <dir> --version <axe version> --dmg <file>
#                                 [--updates] [--notarize] [--bridge <dir>]
#   scripts/remote-app.sh smoke-test --dmg <file> --version <axe version> [--notarized]
#   scripts/remote-app.sh appcast --dmg <file> --version <axe version> --url <url> --out <file> [--notes <file>]
#
# check-update-key  The public half of the update key is in the repository. With --private, the private
#                   half ($SPARKLE_PRIVATE_KEY) is there too, and is the same key.
# package           Builds the app around the staged axe, signs it ($AXE_CODESIGN_IDENTITY, else ad hoc)
#                   and makes the disk image. --updates turns on updates from this repository's latest
#                   release. --notarize sends the image to Apple and staples the answer
#                   ($NOTARIZATION_API_KEY_PATH, $NOTARIZATION_KEY_ID, $NOTARIZATION_ISSUER_ID).
# smoke-test        Opens the image, checks the app's signature and the axe inside, and runs the app once.
# appcast           Signs the image with $SPARKLE_PRIVATE_KEY and writes the feed that offers it.
#
# Versions. The app shows the three numbers of axe's version. What an update compares is those and one
# more: .1 for a release, .0 for a prerelease or a staging build, so a prerelease updates to its release.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT_DIR/AXeRemote"
PUBLIC_KEY_FILE="${AXE_REMOTE_UPDATE_KEY_FILE:-$APP_DIR/update-key.pub}"
REPOSITORY="${GITHUB_REPOSITORY:-cameroncooke/AXe}"
FEED_URL="https://github.com/$REPOSITORY/releases/latest/download/appcast.xml"
DERIVED="${AXE_REMOTE_DERIVED_DATA:-$APP_DIR/.build/xcode}"
VOLUME_NAME="AXe Remote"

fail() {
  echo "remote-app.sh: $1" >&2
  exit 1
}

app_version() {
  [[ "$1" =~ ^([0-9]+\.[0-9]+\.[0-9]+)(-.+)?$ ]] || fail "$1 is not a version: x.y.z or x.y.z-prerelease."
  echo "${BASH_REMATCH[1]}"
}

app_build() {
  local numbers
  numbers=$(app_version "$1")
  if [[ "$1" == *-* ]]; then echo "$numbers.0"; else echo "$numbers.1"; fi
}

public_key() {
  [[ -s "$PUBLIC_KEY_FILE" ]] || fail "AXe Remote's update key is not set up: ${PUBLIC_KEY_FILE#"$ROOT_DIR"/} is missing.
An app released without it could never be updated. AXeRemote/README.md, \"The update key\", has the steps."
  tr -d '[:space:]' < "$PUBLIC_KEY_FILE"
}

# Writes $SPARKLE_PRIVATE_KEY to a file only this user can read, and prints its path.
private_key_file() {
  [[ -n "${SPARKLE_PRIVATE_KEY:-}" ]] || fail "SPARKLE_PRIVATE_KEY is not set: it is the private half of AXe Remote's update key."
  local file
  file=$(mktemp "${TMPDIR:-/tmp}/axe-remote-key.XXXXXX")
  chmod 600 "$file"
  printf '%s\n' "$SPARKLE_PRIVATE_KEY" > "$file"
  echo "$file"
}

check_update_key() {
  local private=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --private) private=true; shift ;;
      *) fail "Unknown argument: $1" ;;
    esac
  done
  local public
  public=$(public_key)
  [[ "$public" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail "${PUBLIC_KEY_FILE#"$ROOT_DIR"/} does not hold a public key: one line of base64, 44 characters."
  if $private; then
    local file derived
    file=$(private_key_file)
    derived=$(swift "$APP_DIR/Tools/update-key.swift" public "$file") || { rm -f "$file"; exit 1; }
    rm -f "$file"
    [[ "$derived" == "$public" ]] || fail "SPARKLE_PRIVATE_KEY is not the key in ${PUBLIC_KEY_FILE#"$ROOT_DIR"/}: apps already installed would refuse this update."
  fi
  echo "AXe Remote's update key is in place."
}

package() {
  local stage='' version='' dmg='' updates=false notarize=false bridge=''
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --stage-dir) stage="${2:-}"; shift 2 ;;
      --version) version="${2:-}"; shift 2 ;;
      --dmg) dmg="${2:-}"; shift 2 ;;
      --bridge) bridge="${2:-}"; shift 2 ;;
      --updates) updates=true; shift ;;
      --notarize) notarize=true; shift ;;
      *) fail "Unknown argument: $1" ;;
    esac
  done
  [[ -n "$stage" && -n "$version" && -n "$dmg" ]] || fail "package needs --stage-dir, --version and --dmg."
  local identity="${AXE_CODESIGN_IDENTITY:--}"
  if $notarize; then
    [[ "$identity" != "-" ]] || fail "Only an app signed with a Developer ID can be notarised: AXE_CODESIGN_IDENTITY is not set."
    [[ -f "${NOTARIZATION_API_KEY_PATH:-}" && -n "${NOTARIZATION_KEY_ID:-}" && -n "${NOTARIZATION_ISSUER_ID:-}" ]] \
      || fail "--notarize needs NOTARIZATION_API_KEY_PATH, NOTARIZATION_KEY_ID and NOTARIZATION_ISSUER_ID."
  fi

  work=$(mktemp -d "${TMPDIR:-/tmp}/axe-remote-package.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  local arguments=(--payload "$stage" --out "$work/image" --version "$(app_version "$version")"
                   --build "$(app_build "$version")" --identity "$identity")
  if $updates; then arguments+=(--feed-url "$FEED_URL" --update-key "$(public_key)"); fi
  if [[ -n "$bridge" ]]; then arguments+=(--bridge "$bridge"); fi
  AXE_REMOTE_DERIVED_DATA="$DERIVED" "$APP_DIR/build-app.sh" "${arguments[@]}" >/dev/null

  # The image holds the app and a way to its home, and nothing else.
  ln -s /Applications "$work/image/Applications"
  rm -f "$dmg"
  hdiutil create -quiet -volname "$VOLUME_NAME" -srcfolder "$work/image" -fs HFS+ -format UDZO -ov "$dmg"
  if [[ "$identity" != "-" ]]; then
    codesign --force --sign "$identity" --timestamp "$dmg"
  fi

  if $notarize; then
    local answer="$work/notary.json"
    xcrun notarytool submit "$dmg" --key "$NOTARIZATION_API_KEY_PATH" --key-id "$NOTARIZATION_KEY_ID" \
      --issuer "$NOTARIZATION_ISSUER_ID" --wait --timeout 45m --output-format json > "$answer" || true
    if [[ "$(jq -r '.status // empty' "$answer" 2>/dev/null)" != "Accepted" ]]; then
      cat "$answer" >&2 || true
      local id
      id=$(jq -r '.id // empty' "$answer" 2>/dev/null || true)
      if [[ -n "$id" ]]; then
        xcrun notarytool log "$id" --key "$NOTARIZATION_API_KEY_PATH" --key-id "$NOTARIZATION_KEY_ID" \
          --issuer "$NOTARIZATION_ISSUER_ID" >&2 || true
      fi
      fail "Apple did not notarise AXe Remote."
    fi
    xcrun stapler staple "$dmg"
  fi
  echo "AXe Remote $(app_version "$version") ($(app_build "$version")): $dmg"
}

smoke_test() {
  local dmg='' version='' notarized=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dmg) dmg="${2:-}"; shift 2 ;;
      --version) version="${2:-}"; shift 2 ;;
      --notarized) notarized=true; shift ;;
      *) fail "Unknown argument: $1" ;;
    esac
  done
  [[ -f "$dmg" && -n "$version" ]] || fail "smoke-test needs --dmg and --version."

  # Not local: the clean-up runs as the script exits, after this function's own names are gone.
  work=$(mktemp -d "${TMPDIR:-/tmp}/axe-remote-smoke.XXXXXX")
  suite="axe-remote-smoke-$$"
  pid=''
  cleanup_smoke() {
    [[ -z "$pid" ]] || kill -9 "$pid" 2>/dev/null || true
    hdiutil detach -quiet "$work/volume" 2>/dev/null || true
    defaults delete "$suite" >/dev/null 2>&1 || true
    rm -f "$HOME/Library/Preferences/$suite.plist"
    rm -rf "$work"
  }
  trap cleanup_smoke EXIT

  if $notarized; then
    xcrun stapler validate "$dmg" >/dev/null || fail "The disk image has no notarisation ticket."
  fi
  mkdir "$work/volume"
  hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/volume" "$dmg"
  [[ -d "$work/volume/$VOLUME_NAME.app" && -L "$work/volume/Applications" ]] || fail "The disk image does not hold the app and a link to Applications."
  # Out of the image, as someone installing it would take it.
  ditto "$work/volume/$VOLUME_NAME.app" "$work/$VOLUME_NAME.app"
  hdiutil detach -quiet "$work/volume"
  local app="$work/$VOLUME_NAME.app"

  codesign --verify --deep --strict "$app" || fail "The app's signature is not valid."
  if $notarized; then
    spctl --assess --type execute "$app" || fail "Gatekeeper would not open the app."
  fi
  local plist="$app/Contents/Info.plist"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == "$(app_version "$version")" ]] || fail "The app is not version $(app_version "$version")."
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")" == "$(app_build "$version")" ]] || fail "The app is not build $(app_build "$version")."
  lipo -archs "$app/Contents/MacOS/$VOLUME_NAME" | grep -qw arm64 || fail "The app is not built for Apple silicon."

  local axe="$app/Contents/Resources/axe/axe" inside
  inside=$("$axe" --version) || fail "The axe inside the app does not run."
  [[ "$inside" == *"$version"* ]] || fail "The axe inside the app is $inside, not $version."
  "$axe" init --print | grep -q "name: axe" || fail "The axe inside the app cannot find its resources."

  # One run, with records and preferences of its own: it must come up, find its axe and quit when asked.
  mkdir "$work/home"
  AXE_REMOTE_HOME="$work/home" AXE_REMOTE_DEFAULTS="$suite" AXE_REMOTE_STATE_FILE="$work/home/app.json" \
    "$app/Contents/MacOS/$VOLUME_NAME" >/dev/null 2>"$work/app.err" &
  pid=$!
  local waited=0
  until [[ "$(jq -r '.axe // empty' "$work/home/app.json" 2>/dev/null)" == *"$version"* ]]; do
    kill -0 "$pid" 2>/dev/null || { tail -5 "$work/app.err" >&2; fail "The app stopped as it started."; }
    [[ $waited -lt 120 ]] || fail "The app did not find its axe within 60 s: $(cat "$work/home/app.json" 2>/dev/null)"
    sleep 0.5
    waited=$((waited + 1))
  done
  [[ "$(jq -r '.windows | join(",")' "$work/home/app.json")" == "welcome" ]] || fail "A first run did not open the welcome window."
  [[ "$(jq -r '.iconVisible' "$work/home/app.json")" == "true" ]] || fail "The app's icon is not in the menu bar."
  kill -TERM "$pid"
  waited=0
  while kill -0 "$pid" 2>/dev/null; do
    [[ $waited -lt 60 ]] || fail "The app did not quit within 30 s of being asked to."
    sleep 0.5
    waited=$((waited + 1))
  done
  pid=''
  echo "AXe Remote smoke test passed: $(app_version "$version") ($(app_build "$version")) with axe $inside."
}

appcast() {
  local dmg='' version='' url='' out='' notes=''
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dmg) dmg="${2:-}"; shift 2 ;;
      --version) version="${2:-}"; shift 2 ;;
      --url) url="${2:-}"; shift 2 ;;
      --out) out="${2:-}"; shift 2 ;;
      --notes) notes="${2:-}"; shift 2 ;;
      *) fail "Unknown argument: $1" ;;
    esac
  done
  [[ -f "$dmg" && -n "$version" && -n "$url" && -n "$out" ]] || fail "appcast needs --dmg, --version, --url and --out."
  # Sparkle's own signing tool comes with the package the app was built against.
  local sign_update
  sign_update=$(find "$DERIVED" -type f -name sign_update -path '*artifacts*' 2>/dev/null | head -1)
  [[ -x "$sign_update" ]] || fail "Sparkle's sign_update is not under $DERIVED: build the app first (package)."
  key=$(private_key_file)
  trap 'rm -f "$key"' EXIT
  local arguments=(--version "$(app_version "$version")" --build "$(app_build "$version")" --archive "$dmg"
                   --url "$url" --sign-update "$sign_update" --key-file "$key" --out "$out")
  if [[ -n "$notes" ]]; then arguments+=(--notes "$notes"); fi
  /usr/bin/python3 "$ROOT_DIR/scripts/remote-app-appcast.py" "${arguments[@]}"
  echo "Appcast for AXe Remote $(app_version "$version"): $out"
}

command="${1:-}"
[[ $# -gt 0 ]] && shift
case "$command" in
  check-update-key) check_update_key "$@" ;;
  package) package "$@" ;;
  smoke-test) smoke_test "$@" ;;
  appcast) appcast "$@" ;;
  version) app_version "${1:-}" ;;
  build) app_build "${1:-}" ;;
  *) fail "Unknown command: ${command:-none}. See the top of this script." ;;
esac
