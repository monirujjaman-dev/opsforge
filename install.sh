#!/usr/bin/env bash
# OpsForge public installer. Intended for: curl -fsSL URL | sudo bash
set -Eeuo pipefail

REPO="${OPFORGE_REPOSITORY:-monirujjaman-dev/opsforge}"
VERSION="${OPFORGE_VERSION:-latest}"
PREFIX="${OPFORGE_PREFIX:-/opt/opsforge}"
BIN_DIR="${OPFORGE_BIN_DIR:-/usr/local/bin}"
WORK="$(mktemp -d)"
STAGE=""
trap '[[ -z "$STAGE" ]] || rm -rf "$STAGE"; rm -rf "$WORK"' EXIT

log() { printf '[OpsForge installer] %s\n' "$*"; }
fail() { printf '[OpsForge installer] ERROR: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"; }

[[ "${EUID}" -eq 0 ]] || fail "Run with sudo: curl -fsSL <installer-url> | sudo bash"
need curl; need tar; need sha256sum; need grep; need install; need python3
case "$(uname -s)" in Linux) ;; *) fail "OpsForge supports Linux only.";; esac
case "$(uname -m)" in x86_64|aarch64|arm64) ;; *) fail "Unsupported CPU architecture: $(uname -m)";; esac

if [[ "$VERSION" == latest ]]; then
  VERSION="$(curl -fsSL --retry 3 "https://api.github.com/repos/${REPO}/releases/latest" | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')" ||
    fail "Could not resolve latest GitHub release."
fi
[[ "$VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]] || fail "Invalid release tag: $VERSION"

BASE="https://github.com/${REPO}/releases/download/${VERSION}"
ARCHIVE="opsforge-${VERSION}.tar.gz"
log "Downloading OpsForge ${VERSION} from ${REPO}..."
curl -fL --retry 3 "$BASE/$ARCHIVE" -o "$WORK/$ARCHIVE"
curl -fL --retry 3 "$BASE/SHA256SUMS" -o "$WORK/SHA256SUMS"
(
  cd "$WORK"
  grep -E "^[a-fA-F0-9]{64}[[:space:]]+\\*?${ARCHIVE//./\\.}$" SHA256SUMS > expected.sha256 || fail "Checksum entry for $ARCHIVE is missing."
  sha256sum -c expected.sha256
)

mkdir "$WORK/unpack"
if tar -tzf "$WORK/$ARCHIVE" | grep -Eq '(^/|(^|/)\.\.(/|$))'; then fail "Archive contains an unsafe path."; fi
tar -xzf "$WORK/$ARCHIVE" -C "$WORK/unpack" --no-same-owner
SOURCE="$WORK/unpack"
[[ -f "$SOURCE/opsforge.sh" && -f "$SOURCE/VERSION" ]] || fail "Downloaded archive does not contain an OpsForge source tree."
[[ "$(tr -d '[:space:]' < "$SOURCE/VERSION")" == "${VERSION#v}" ]] || fail "Archive version does not match release tag."
[[ ! -e "$PREFIX" ]] || fail "Install directory already exists: $PREFIX. Back it up or remove it explicitly before reinstalling."
[[ ! -e "$BIN_DIR/opsforge" && ! -L "$BIN_DIR/opsforge" ]] || fail "Launcher already exists: $BIN_DIR/opsforge. Remove or inspect it before reinstalling."
install -d -m 0755 "$(dirname "$PREFIX")" "$BIN_DIR"
STAGE="${PREFIX}.staging.$$"
[[ ! -e "$STAGE" ]] || fail "Staging path already exists: $STAGE"
install -d -m 0755 "$STAGE"
cp -a "$SOURCE/." "$STAGE/"
find "$STAGE" -type f -name '*.sh' -exec chmod 0755 {} +
mv "$STAGE" "$PREFIX"
STAGE=""
if ! ln -s "$PREFIX/opsforge.sh" "$BIN_DIR/opsforge"; then
  rm -rf "$PREFIX"
  fail "Could not create launcher; rolled back installation directory."
fi
log "Installed OpsForge ${VERSION} to $PREFIX"
log "Launcher: $BIN_DIR/opsforge"
log "Run: opsforge --check"
log "The installer does not install third-party dependencies or configure credentials."
