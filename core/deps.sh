#!/usr/bin/env bash
# Install the third-party tools OpsForge uses: gum, yq, jq, git, curl, flock,
# Docker Engine and Caddy. Shared by install.sh, bootstrap/install.sh and the
# in-app installers, so it depends on nothing else in OpsForge.
#
# Supports apt (Debian/Ubuntu) and dnf (Fedora, RHEL and its rebuilds) on
# amd64 and arm64. Each tool comes from its project's official source:
#   gum     GitHub release tarball (pinned, checksum verified)
#   yq      Mike Farah's release binary (checksum verified). Never the snap or
#           the Python "yq" package.
#   docker  Docker's convenience script, or Docker's dnf repository on RHEL
#           rebuilds that the script does not know (Rocky, Alma, Oracle)
#   caddy   Caddy's apt repository (Cloudsmith) or its Fedora COPR
#   others  the distribution's packages

OPFORGE_TOOLS_BIN_DIR="${OPFORGE_TOOLS_BIN_DIR:-/usr/local/bin}"
OPFORGE_GUM_VERSION="${OPFORGE_GUM_VERSION:-v0.17.0}"
OPFORGE_YQ_VERSION="${OPFORGE_YQ_VERSION:-latest}"
OPFORGE_DOCKER_SCRIPT_URL="${OPFORGE_DOCKER_SCRIPT_URL:-https://get.docker.com}"
OPFORGE_OS_RELEASE="${OPFORGE_OS_RELEASE:-/etc/os-release}"
OPFORGE_APT_KEYRINGS="${OPFORGE_APT_KEYRINGS:-/usr/share/keyrings}"
OPFORGE_APT_SOURCES="${OPFORGE_APT_SOURCES:-/etc/apt/sources.list.d}"

# Tools OpsForge cannot start without, in install order. Docker and Caddy
# are optional and installed on request.
# shellcheck disable=SC2034  # used by install.sh and bootstrap/install.sh
DEPS_REQUIRED=(curl git jq flock yq gum)

_deps_apt_updated=0

deps_sudo() { if (( EUID == 0 )); then "$@"; else sudo -- "$@"; fi; }
deps_have() { command -v "$1" >/dev/null 2>&1; }
deps_err() { printf '  %s\n' "$*" >&2; }

deps_arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    *) return 1 ;;
  esac
}

# Read one field of os-release in a subshell so nothing leaks to the caller.
deps_os_field() {
  # shellcheck source=/dev/null
  ( . "$OPFORGE_OS_RELEASE" 2>/dev/null || exit 0
    case "$1" in ID) printf '%s' "${ID:-}" ;; ID_LIKE) printf '%s' "${ID_LIKE:-}" ;; esac )
}

deps_pkg_manager() {
  if deps_have apt-get; then echo apt
  elif deps_have dnf; then echo dnf
  else return 1
  fi
}

deps_pkg_install() {
  case "$(deps_pkg_manager)" in
    apt)
      if (( ! _deps_apt_updated )); then
        deps_sudo env DEBIAN_FRONTEND=noninteractive apt-get update -q || return
        _deps_apt_updated=1
      fi
      deps_sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$@" ;;
    dnf) deps_sudo dnf install -y -q "$@" ;;
    *) deps_err 'No supported package manager (apt-get or dnf) found.'; return 1 ;;
  esac
}

deps_download() { curl -fsSL --retry 3 -o "$2" "$1"; }

deps_verify_sha256() {
  local file="$1" expected="$2" actual
  [[ "$expected" =~ ^[0-9a-fA-F]{64}$ ]] || { deps_err "No checksum published for $(basename "$file")."; return 1; }
  actual="$(sha256sum "$file" | awk '{print $1}')"
  [[ "${actual,,}" == "${expected,,}" ]] || { deps_err "Checksum mismatch for $(basename "$file"); not installing it."; return 1; }
}

# OpsForge needs Mike Farah's yq v4. Python yq (apt package "yq") has a
# different syntax. The snap build works since OpsForge 0.3.3.
deps_yq_ok() { deps_have yq && yq --version 2>&1 | grep -q 'mikefarah'; }

# Is TOOL already usable?
deps_present() {
  case "$1" in
    yq) deps_yq_ok ;;
    *) deps_have "$1" ;;
  esac
}

deps_version() {
  case "$1" in
    caddy) caddy version 2>/dev/null | awk 'NR==1{print $1}' ;;
    flock) flock --version 2>/dev/null | head -1 ;;
    *) "$1" --version 2>/dev/null | head -1 ;;
  esac
}

deps_install_gum() {
  local arch tarch ver name base dir bin rc=0
  arch="$(deps_arch)" || { deps_err "Unsupported CPU architecture: $(uname -m)"; return 1; }
  case "$arch" in amd64) tarch=x86_64 ;; arm64) tarch=arm64 ;; esac
  ver="$OPFORGE_GUM_VERSION"; [[ "$ver" == v* ]] || ver="v$ver"
  name="gum_${ver#v}_Linux_${tarch}.tar.gz"
  base="https://github.com/charmbracelet/gum/releases/download/$ver"
  dir="$(mktemp -d)"
  {
    deps_download "$base/$name" "$dir/$name" &&
      deps_download "$base/checksums.txt" "$dir/checksums.txt" &&
      deps_verify_sha256 "$dir/$name" "$(awk -v n="$name" '$2 == n || $2 == "*" n {print $1; exit}' "$dir/checksums.txt")" &&
      mkdir "$dir/x" && tar -xzf "$dir/$name" -C "$dir/x" --no-same-owner &&
      bin="$(find "$dir/x" -type f -name gum | head -1)" && [[ -n "$bin" ]] &&
      deps_sudo install -d -m 0755 "$OPFORGE_TOOLS_BIN_DIR" &&
      deps_sudo install -m 0755 "$bin" "$OPFORGE_TOOLS_BIN_DIR/gum"
  } || rc=1
  rm -rf "$dir"
  return "$rc"
}

# yq publishes one "checksums" file with many hashes per line; the column
# order is listed in "checksums_hashes_order".
deps_install_yq() {
  local arch name base dir col rc=0
  arch="$(deps_arch)" || { deps_err "Unsupported CPU architecture: $(uname -m)"; return 1; }
  name="yq_linux_$arch"
  if [[ "$OPFORGE_YQ_VERSION" == latest ]]; then
    base='https://github.com/mikefarah/yq/releases/latest/download'
  else
    base="https://github.com/mikefarah/yq/releases/download/$OPFORGE_YQ_VERSION"
  fi
  dir="$(mktemp -d)"
  {
    deps_download "$base/$name" "$dir/$name" &&
      deps_download "$base/checksums" "$dir/checksums" &&
      deps_download "$base/checksums_hashes_order" "$dir/order" &&
      col="$(grep -nx 'SHA-256' "$dir/order" | cut -d: -f1)" && [[ -n "$col" ]] &&
      deps_verify_sha256 "$dir/$name" "$(awk -v n="$name" -v c="$((col + 1))" '$1 == n {print $c; exit}' "$dir/checksums")" &&
      deps_sudo install -d -m 0755 "$OPFORGE_TOOLS_BIN_DIR" &&
      deps_sudo install -m 0755 "$dir/$name" "$OPFORGE_TOOLS_BIN_DIR/yq"
  } || rc=1
  rm -rf "$dir"
  ((rc == 0)) || return 1
  if ! deps_yq_ok; then
    deps_err "Installed yq to $OPFORGE_TOOLS_BIN_DIR/yq, but '$(command -v yq)' comes first in PATH and is not Mike Farah yq."
    return 1
  fi
}

deps_install_docker() {
  local id like script rc=0
  id="$(deps_os_field ID)"; like=" $(deps_os_field ID_LIKE) "
  case "$id" in
    ubuntu|debian|raspbian|fedora|centos|rhel)
      script="$(mktemp)"
      { deps_download "$OPFORGE_DOCKER_SCRIPT_URL" "$script" && deps_sudo sh "$script"; } || rc=1
      rm -f -- "$script"
      ;;
    *)
      if [[ "$like" == *" rhel "* || "$like" == *" centos "* ]] && deps_have dnf; then
        { deps_pkg_install dnf-plugins-core &&
            deps_sudo dnf config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo &&
            deps_pkg_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; } || rc=1
      else
        deps_err "Automatic Docker install does not support ${id:-this system}. See https://docs.docker.com/engine/install/"
        return 1
      fi
      ;;
  esac
  ((rc == 0)) || return 1
  deps_enable_service docker
}

deps_install_caddy() {
  local key list
  case "$(deps_pkg_manager)" in
    apt)
      key="$OPFORGE_APT_KEYRINGS/caddy-stable-archive-keyring.gpg"
      list="$OPFORGE_APT_SOURCES/caddy-stable.list"
      deps_pkg_install debian-keyring debian-archive-keyring apt-transport-https curl gnupg || return
      curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | deps_sudo gpg --dearmor --yes -o "$key" || return
      curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' | deps_sudo tee "$list" >/dev/null || return
      deps_sudo chmod o+r "$key" "$list"
      _deps_apt_updated=0
      deps_pkg_install caddy || return
      ;;
    dnf)
      deps_pkg_install 'dnf-command(copr)' || return
      deps_sudo dnf copr enable -y @caddy/caddy || return
      deps_pkg_install caddy || return
      ;;
    *)
      deps_err 'Automatic Caddy install supports apt and dnf. See https://caddyserver.com/docs/install'
      return 1
      ;;
  esac
  deps_enable_service caddy
}

# Start a service now and at boot. A failure here (no systemd in a container,
# port 80 already taken for Caddy) is reported but does not undo the install.
deps_enable_service() {
  deps_have systemctl || return 0
  deps_sudo systemctl enable --now "$1" >/dev/null 2>&1 ||
    deps_err "Installed $1, but could not start its service. Check: systemctl status $1"
  return 0
}

deps_install() {
  case "$1" in
    gum) deps_install_gum ;;
    yq) deps_install_yq ;;
    docker) deps_install_docker ;;
    caddy) deps_install_caddy ;;
    flock) deps_pkg_install util-linux ;;
    curl|git|jq) deps_pkg_install "$1" ;;
    *) deps_err "Unknown tool: $1"; return 1 ;;
  esac
}

# Install each TOOL that is missing, printing one progress line per tool.
# Sets DEPS_FAILED to the tools that could not be installed; returns 1 if any.
deps_ensure() {
  local tool i=0 n=$# out
  DEPS_FAILED=()
  for tool in "$@"; do
    i=$((i + 1))
    if deps_present "$tool"; then
      printf '[%d/%d] %-7s already installed: %s\n' "$i" "$n" "$tool" "$(deps_version "$tool")"
      continue
    fi
    case "$tool" in
      docker|caddy) printf '[%d/%d] %-7s installing (this can take a few minutes)...\n' "$i" "$n" "$tool" ;;
      *) printf '[%d/%d] %-7s installing...\n' "$i" "$n" "$tool" ;;
    esac
    out="$(mktemp)"
    if deps_install "$tool" >"$out" 2>&1 && deps_present "$tool"; then
      printf '      %-7s installed: %s\n' "$tool" "$(deps_version "$tool")"
    else
      printf '      %-7s FAILED. Last output:\n' "$tool"
      tail -n 15 "$out" | sed 's/^/        /'
      DEPS_FAILED+=("$tool")
    fi
    rm -f -- "$out"
  done
  ((${#DEPS_FAILED[@]} == 0))
}
