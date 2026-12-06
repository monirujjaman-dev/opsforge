#!/usr/bin/env bash
# OpsForge public installer. Intended for: curl -fsSL URL | sudo bash
# Options (pass after "bash -s --"):
#   --no-docker     do not install Docker Engine
#   --no-caddy      do not install Caddy
#   --no-tools      install OpsForge only, no third-party tools
#   --tools-only    install the tools for an existing OpsForge install
#   -y, --yes       do not ask questions
#   -h, --help      show this help

REPO="${OPFORGE_REPOSITORY:-monirujjaman-dev/opsforge}"
VERSION="${OPFORGE_VERSION:-latest}"
PREFIX="${OPFORGE_PREFIX:-/opt/opsforge}"
BIN_DIR="${OPFORGE_BIN_DIR:-/usr/local/bin}"
# 1 = install, 0 = skip, ask = ask on the terminal (install when there is none).
WANT_TOOLS="${OPFORGE_INSTALL_TOOLS:-1}"
WANT_DOCKER="${OPFORGE_INSTALL_DOCKER:-ask}"
WANT_CADDY="${OPFORGE_INSTALL_CADDY:-ask}"
ASSUME_YES="${OPFORGE_ASSUME_YES:-0}"
TOOLS_ONLY=0
INSTALLER_TTY="${OPFORGE_INSTALLER_TTY:-/dev/tty}"
WORK=""
STAGE=""

log() { printf '[OpsForge installer] %s\n' "$*"; }
fail() { printf '[OpsForge installer] ERROR: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"; }

parse_args() {
  while (($#)); do
    case "$1" in
      --no-docker) WANT_DOCKER=0 ;;
      --no-caddy) WANT_CADDY=0 ;;
      --no-tools) WANT_TOOLS=0 ;;
      --tools-only) TOOLS_ONLY=1 ;;
      -y|--yes) ASSUME_YES=1 ;;
      -h|--help)
        printf 'Usage: curl -fsSL <installer-url> | sudo bash -s -- [--no-docker] [--no-caddy] [--no-tools] [--tools-only] [--yes]\n'
        exit 0 ;;
      *) fail "Unknown option: $1 (try --help)" ;;
    esac
    shift
  done
  [[ "$TOOLS_ONLY" == 0 || "$WANT_TOOLS" != 0 ]] || fail '--tools-only and --no-tools cannot be used together.'
}

# Ask a yes/no question on the terminal, default yes. Under `curl | bash`
# stdin is the script, so read from the terminal directly. Without one, yes.
ask_yes() {
  local answer=''
  [[ "$ASSUME_YES" == 1 ]] && return 0
  { : < "$INSTALLER_TTY"; } 2>/dev/null || return 0
  printf '%s [Y/n] ' "$1" >&2
  IFS= read -r answer < "$INSTALLER_TTY" || answer=''
  [[ ! "$answer" =~ ^[Nn] ]]
}

# Resolve one optional tool's setting to 1 or 0.
decide() {
  local tool="$1" want="$2" question="$3"
  case "$want" in
    0|no|false) echo 0 ;;
    ask) if deps_present "$tool" || ask_yes "$question"; then echo 1; else echo 0; fi ;;
    *) echo 1 ;;
  esac
}

download_release() {
  if [[ "$VERSION" == latest ]]; then
    VERSION="$(curl -fsSL --retry 3 "https://api.github.com/repos/${REPO}/releases/latest" | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')" ||
      fail "Could not resolve latest GitHub release."
  fi
  [[ "$VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]] || fail "Invalid release tag: $VERSION"

  local base="https://github.com/${REPO}/releases/download/${VERSION}"
  ARCHIVE="opsforge-${VERSION}.tar.gz"
  log "Downloading OpsForge ${VERSION} from ${REPO}..."
  curl -fL --retry 3 "$base/$ARCHIVE" -o "$WORK/$ARCHIVE"
  curl -fL --retry 3 "$base/SHA256SUMS" -o "$WORK/SHA256SUMS"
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
}

install_opsforge() {
  [[ ! -e "$PREFIX" ]] || fail "Install directory already exists: $PREFIX. Back it up or remove it explicitly before reinstalling. To install only the tools, rerun with --tools-only."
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
}

# Install gum, yq, jq, git, curl, flock, and (unless declined) Docker and Caddy,
# using core/deps.sh from the verified release. Returns 1 if any failed.
install_tools() {
  local lib="$SOURCE/core/deps.sh" tools docker caddy
  if [[ ! -f "$lib" ]]; then
    log "OpsForge ${VERSION} predates automatic tool installation; install gum, yq, jq, git and flock yourself (see docs/installation.md)."
    return 0
  fi
  # shellcheck source=core/deps.sh
  . "$lib"
  deps_pkg_manager >/dev/null || { log 'No apt-get or dnf found, so tools were not installed. See docs/installation.md.'; return 1; }
  docker="$(decide docker "$WANT_DOCKER" 'Install Docker Engine (needed to host Docker apps)?')"
  caddy="$(decide caddy "$WANT_CADDY" 'Install Caddy (reverse proxy with automatic HTTPS)?')"
  tools=("${DEPS_REQUIRED[@]}")
  [[ "$docker" == 0 ]] || tools+=(docker)
  [[ "$caddy" == 0 ]] || tools+=(caddy)
  log "Checking tools: ${tools[*]}"
  if deps_ensure "${tools[@]}"; then
    [[ "$docker" == 1 && -n "${SUDO_USER:-}" && "${SUDO_USER}" != root ]] &&
      ! id -nG "$SUDO_USER" 2>/dev/null | grep -qw docker &&
      log "To run docker without sudo: sudo usermod -aG docker $SUDO_USER (gives that user root-level access; log in again after)."
    return 0
  fi
  log "Could not install: ${DEPS_FAILED[*]}"
  return 1
}

main() {
  set -Eeuo pipefail
  WORK="$(mktemp -d)"
  trap '[[ -z "$STAGE" ]] || rm -rf "$STAGE"; rm -rf "$WORK"' EXIT
  parse_args "$@"

  [[ "${EUID}" -eq 0 ]] || fail "Run with sudo: curl -fsSL <installer-url> | sudo bash"
  need curl; need tar; need sha256sum; need grep; need install; need python3
  case "$(uname -s)" in Linux) ;; *) fail "OpsForge supports Linux only.";; esac
  case "$(uname -m)" in x86_64|aarch64|arm64) ;; *) fail "Unsupported CPU architecture: $(uname -m)";; esac

  download_release
  [[ "$TOOLS_ONLY" == 1 ]] || install_opsforge

  if [[ "$WANT_TOOLS" == 0 ]]; then
    log 'Skipped tool installation (--no-tools). Run: opsforge --check'
    return 0
  fi
  if install_tools; then
    log "Done. Run: opsforge"
  else
    log 'Some tools failed to install. Fix the error above, then rerun with --tools-only:'
    log "  curl -fsSL https://raw.githubusercontent.com/${REPO}/main/install.sh | sudo bash -s -- --tools-only"
    return 1
  fi
}

# Run unless sourced (tests source this file to call its functions).
if [[ "${BASH_SOURCE[0]:-$0}" == "$0" ]]; then main "$@"; fi
