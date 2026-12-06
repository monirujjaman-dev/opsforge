#!/usr/bin/env bash
# Runtime management: side-by-side .NET and Node.js versions for systemd apps.
#
# Layout (all paths overridable for tests and non-standard hosts):
#   $OPFORGE_NODE_ROOT/v<X.Y.Z>/      official Node.js tarballs, one per version
#   $OPFORGE_NODE_ROOT/current        symlink to the default version
#   $OPFORGE_DOTNET_ROOT/             one shared .NET root (dotnet-install.sh);
#                                     SDKs and runtimes live side by side in it
#   $OPFORGE_RUNTIME_BIN_DIR          node, npm, npx, corepack and dotnet links
#
# Apps hosted with systemd pick a runtime with a drop-in unit file that puts
# that runtime first on PATH, so the app's own unit file stays untouched.

runtime_node_root() { printf '%s' "${OPFORGE_NODE_ROOT:-/opt/nodejs}"; }
runtime_dotnet_root() { printf '%s' "${OPFORGE_DOTNET_ROOT:-/opt/dotnet}"; }
runtime_bin_dir() { printf '%s' "${OPFORGE_RUNTIME_BIN_DIR:-/usr/local/bin}"; }
runtime_systemd_dir() { printf '%s' "${OPFORGE_SYSTEMD_DIR:-/etc/systemd/system}"; }
runtime_dotnet_etc() { printf '%s' "${OPFORGE_DOTNET_ETC:-/etc/dotnet}"; }
runtime_node_mirror() { printf '%s' "${OPFORGE_NODE_MIRROR:-https://nodejs.org/dist}"; }
runtime_dotnet_install_url() { printf '%s' "${OPFORGE_DOTNET_INSTALL_URL:-https://dot.net/v1/dotnet-install.sh}"; }
runtime_default_path() { printf '%s' '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'; }

runtime_valid_node_version() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
runtime_valid_dotnet_version() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]]; }
runtime_valid_dotnet_channel() { [[ "$1" =~ ^([0-9]+\.[0-9]+|LTS|STS)$ ]]; }
runtime_dotnet_frameworks=(Microsoft.NETCore.App Microsoft.AspNetCore.App)

# Installs write under /opt, /usr/local/bin and /etc, so they run through
# sudo unless OPFORGE_RUNTIME_SUDO=0 (for roots the current user owns).
runtime_sudo() { if [[ "${OPFORGE_RUNTIME_SUDO:-1}" == 0 ]]; then "$@"; else opsforge_sudo "$@"; fi; }

runtime_fail() { opsforge_error "$*"; return 1; }

# Node.js architecture name for this machine, as used in nodejs.org file names.
runtime_node_arch() {
  case "${OPFORGE_NODE_ARCH:-$(uname -m)}" in
    x86_64|amd64|x64) printf 'x64';;
    aarch64|arm64) printf 'arm64';;
    *) runtime_fail "Unsupported CPU architecture for Node.js: $(uname -m)";;
  esac
}

# Print the Node.js release index (JSON) from the mirror.
runtime_node_index() {
  if [[ -n "${OPFORGE_NODE_INDEX_FILE:-}" ]]; then cat -- "$OPFORGE_NODE_INDEX_FILE"; return; fi
  curl -fsSL --retry 3 "$(runtime_node_mirror)/index.json"
}

# Resolve lts | latest | 22 | 22.11 | 22.11.0 | v22.11.0 to an exact stable
# version that has a Linux build for this machine.
runtime_node_resolve() {
  local spec="${1#v}" arch index version
  [[ "$spec" =~ ^(lts|latest|[0-9]+(\.[0-9]+){0,2})$ ]] || { runtime_fail "Invalid Node.js version: $1 (use lts, latest, 22, 22.11 or 22.11.0)"; return; }
  arch="$(runtime_node_arch)" || return
  index="$(runtime_node_index)" || { runtime_fail 'Could not download the Node.js release index.'; return; }
  version="$(jq -r --arg spec "$spec" --arg file "linux-$arch" '
    [ .[] | select((.version | test("-")) | not) | select(.files | index($file)) ] as $stable
    | if $spec == "latest" then $stable[0].version
      elif $spec == "lts" then ([ $stable[] | select(.lts != false) ][0].version)
      else ([ $stable[] | select((.version | ltrimstr("v")) as $v | $v == $spec or ($v | startswith($spec + "."))) ][0].version)
      end // empty' <<<"$index")" || { runtime_fail 'Could not read the Node.js release index.'; return; }
  [[ -n "$version" ]] || { runtime_fail "No Node.js release matches $1 for linux-$arch."; return; }
  printf '%s' "${version#v}"
}

runtime_node_installed() { [[ -x "$(runtime_node_root)/v$1/bin/node" ]]; }

runtime_node_default() {
  local link
  link="$(readlink -- "$(runtime_node_root)/current" 2>/dev/null)" || return 0
  link="${link##*/}"; printf '%s' "${link#v}"
}

# One installed version per line, ascending.
runtime_node_versions() {
  local d root; root="$(runtime_node_root)"
  [[ -d "$root" ]] || return 0
  for d in "$root"/v*/; do
    d="${d%/}"; d="${d##*/v}"
    runtime_valid_node_version "$d" && runtime_node_installed "$d" && printf '%s\n' "$d"
  done | sort -V
}

runtime_node_list() {
  local v def found=0
  def="$(runtime_node_default)"
  while IFS= read -r v; do
    found=1
    if [[ "$v" == "$def" ]]; then printf '  %s (default)\n' "$v"; else printf '  %s\n' "$v"; fi
  done < <(runtime_node_versions)
  (( found )) || printf '  none installed\n'
}

runtime_node_install() {
  local version tmp arch name root mirror bin
  version="$(runtime_node_resolve "${1:-lts}")" || return
  if runtime_node_installed "$version"; then opsforge_info "Node.js $version is already installed."; return 0; fi
  for bin in curl tar xz sha256sum; do opsforge_require "$bin" || return; done
  arch="$(runtime_node_arch)" || return
  root="$(runtime_node_root)"; mirror="$(runtime_node_mirror)"
  name="node-v$version-linux-$arch"
  tmp="$(mktemp -d)"
  opsforge_info "Downloading Node.js $version ($arch)..."
  if ! curl -fsSL --retry 3 -o "$tmp/$name.tar.xz" "$mirror/v$version/$name.tar.xz" ||
     ! curl -fsSL --retry 3 -o "$tmp/SHASUMS256.txt" "$mirror/v$version/SHASUMS256.txt"; then
    rm -rf -- "$tmp"; runtime_fail "Download of Node.js $version failed."; return
  fi
  # Check the archive against the release's published SHA-256 list.
  if ! (cd "$tmp" && grep -E "^[0-9a-f]{64}  $name\.tar\.xz$" SHASUMS256.txt | sha256sum -c --status -); then
    rm -rf -- "$tmp"; runtime_fail "Checksum verification failed for $name.tar.xz."; return
  fi
  runtime_sudo mkdir -p "$root" || { rm -rf -- "$tmp"; return 1; }
  # Extract next to the final path, then rename, so a failed extract never
  # leaves a half-installed version behind.
  runtime_sudo rm -rf -- "$root/.v$version.partial"
  if ! runtime_sudo mkdir -p "$root/.v$version.partial" ||
     ! runtime_sudo tar -xJf "$tmp/$name.tar.xz" -C "$root/.v$version.partial" --strip-components=1 --no-same-owner ||
     ! runtime_sudo mv -T -- "$root/.v$version.partial" "$root/v$version"; then
    runtime_sudo rm -rf -- "$root/.v$version.partial"; rm -rf -- "$tmp"
    runtime_fail "Could not install Node.js $version into $root."; return
  fi
  rm -rf -- "$tmp"
  opsforge_audit "runtime-install:node:$version" success
  opsforge_success "Installed Node.js $version in $root/v$version"
  [[ -n "$(runtime_node_default)" ]] || runtime_node_set_default "$version"
}

# Point $root/current and the command links at one installed version.
runtime_node_set_default() {
  local version="${1#v}" root bin tool
  runtime_valid_node_version "$version" || { runtime_fail "Invalid Node.js version: $1"; return; }
  runtime_node_installed "$version" || { runtime_fail "Node.js $version is not installed."; return; }
  root="$(runtime_node_root)"; bin="$(runtime_bin_dir)"
  runtime_sudo ln -sfn "v$version" "$root/.current.new" &&
    runtime_sudo mv -Tf -- "$root/.current.new" "$root/current" || return
  runtime_sudo mkdir -p "$bin" || return
  for tool in node npm npx corepack; do
    if [[ -e "$root/current/bin/$tool" || -L "$root/current/bin/$tool" ]]; then
      runtime_sudo ln -sfn "$root/current/bin/$tool" "$bin/$tool" || return
    fi
  done
  opsforge_audit "runtime-default:node:$version" success
  opsforge_success "Node.js $version is now the default (node in $bin)."
}

# Print the registered app names that pin RUNTIME VERSION.
runtime_apps_using() {
  local runtime="$1" version="$2" dir f
  dir="$OPFORGE_CONFIG_DIR/applications"
  [[ -d "$dir" ]] || return 0
  while IFS= read -r f; do
    [[ "$(yq -r '.runtime.name // ""' < "$f")" == "$runtime" ]] || continue
    [[ "$(yq -r '.runtime.version // ""' < "$f")" == "$version" ]] || continue
    yq -r '.name' < "$f"
  done < <(find "$dir" -maxdepth 1 -type f -name '*.yml' | sort)
}

runtime_node_remove() {
  local version="${1#v}" users
  runtime_valid_node_version "$version" || { runtime_fail "Invalid Node.js version: $1"; return; }
  runtime_node_installed "$version" || { runtime_fail "Node.js $version is not installed."; return; }
  [[ "$version" != "$(runtime_node_default)" ]] || { runtime_fail "Node.js $version is the default. Set another default first."; return; }
  users="$(runtime_apps_using node "$version")"
  [[ -z "$users" ]] || { runtime_fail "Node.js $version is used by: ${users//$'\n'/, }. Assign those apps another version first."; return; }
  runtime_sudo rm -rf -- "$(runtime_node_root)/v$version" || return
  opsforge_audit "runtime-remove:node:$version" success
  opsforge_success "Removed Node.js $version."
}

# --- .NET -------------------------------------------------------------------

# Lines of "sdk VERSION" and "FRAMEWORK VERSION", sorted.
runtime_dotnet_items() {
  local root d fw; root="$(runtime_dotnet_root)"
  if [[ -d "$root/sdk" ]]; then
    for d in "$root"/sdk/*/; do d="${d%/}"; d="${d##*/}"; runtime_valid_dotnet_version "$d" && printf 'sdk %s\n' "$d"; done | sort -V
  fi
  for fw in "${runtime_dotnet_frameworks[@]}"; do
    [[ -d "$root/shared/$fw" ]] || continue
    for d in "$root/shared/$fw"/*/; do d="${d%/}"; d="${d##*/}"; runtime_valid_dotnet_version "$d" && printf '%s %s\n' "$fw" "$d"; done | sort -V
  done
}

runtime_dotnet_list() {
  local items
  items="$(runtime_dotnet_items)"
  if [[ -z "$items" ]]; then printf '  none installed in %s\n' "$(runtime_dotnet_root)"; return 0; fi
  printf '%s\n' "$items" | sed 's/^/  /'
}

# True when a runtime of CHANNEL (major.minor) is installed.
runtime_dotnet_has_channel() {
  local channel="$1" root d; root="$(runtime_dotnet_root)"
  for d in "$root"/shared/Microsoft.NETCore.App/"$channel".*/; do [[ -d "$d" ]] && return 0; done
  return 1
}

# Install an SDK (kind=sdk), the ASP.NET Core runtime (aspnetcore, which also
# brings the .NET runtime) or the bare .NET runtime (dotnet) from a channel
# (8.0, 9.0, LTS, STS) or an exact version.
runtime_dotnet_install() {
  local channel="${1:-LTS}" kind="${2:-sdk}" root tmp args=()
  case "$kind" in sdk|aspnetcore|dotnet) ;; *) runtime_fail "Unknown .NET install kind: $kind (use sdk, aspnetcore or dotnet)"; return;; esac
  if runtime_valid_dotnet_channel "$channel"; then args+=(--channel "$channel")
  elif runtime_valid_dotnet_version "$channel"; then args+=(--version "$channel")
  else runtime_fail "Invalid .NET channel or version: $channel (use 8.0, 9.0, LTS, STS or an exact version)"; return; fi
  [[ "$kind" == sdk ]] || args+=(--runtime "$kind")
  opsforge_require curl || return
  root="$(runtime_dotnet_root)"
  runtime_dotnet_warn_package_install
  tmp="$(mktemp -d)"
  opsforge_info "Downloading the .NET install script..."
  curl -fsSL --retry 3 -o "$tmp/dotnet-install.sh" "$(runtime_dotnet_install_url)" || { rm -rf -- "$tmp"; runtime_fail 'Could not download dotnet-install.sh.'; return; }
  runtime_sudo mkdir -p "$root" || { rm -rf -- "$tmp"; return 1; }
  if ! opsforge_run "runtime-install:dotnet:$kind:$channel" runtime_sudo bash "$tmp/dotnet-install.sh" --install-dir "$root" --no-path "${args[@]}"; then
    rm -rf -- "$tmp"; runtime_fail "Installing .NET $kind $channel failed."; return
  fi
  rm -rf -- "$tmp"
  runtime_dotnet_link || return
  opsforge_audit "runtime-install:dotnet:$kind:$channel" success
  opsforge_success "Installed .NET $kind $channel in $root"
}

# Make `dotnet` and framework-dependent app hosts find the shared root.
runtime_dotnet_link() {
  local root bin etc current; root="$(runtime_dotnet_root)"; bin="$(runtime_bin_dir)"; etc="$(runtime_dotnet_etc)"
  [[ -x "$root/dotnet" ]] || return 0
  current="$(readlink -- "$bin/dotnet" 2>/dev/null || true)"
  if [[ ( ! -e "$bin/dotnet" && ! -L "$bin/dotnet" ) || "$current" == "$root/dotnet" ]]; then
    runtime_sudo mkdir -p "$bin" && runtime_sudo ln -sfn "$root/dotnet" "$bin/dotnet" || return
  else
    opsforge_warn "$bin/dotnet already points elsewhere; left it unchanged."
  fi
  # App hosts (./MyApp) read /etc/dotnet/install_location to find .NET.
  if [[ ! -f "$etc/install_location" ]]; then
    runtime_sudo mkdir -p "$etc" && printf '%s\n' "$root" | runtime_sudo tee "$etc/install_location" >/dev/null || return
  elif [[ "$(head -n1 "$etc/install_location")" != "$root" ]]; then
    opsforge_warn "$etc/install_location points to $(head -n1 "$etc/install_location"), not $root."
  fi
}

runtime_dotnet_warn_package_install() {
  local d
  for d in /usr/lib/dotnet /usr/share/dotnet; do
    [[ "$d" != "$(runtime_dotnet_root)" && -x "$d/dotnet" ]] &&
      opsforge_warn ".NET from OS packages is in $d. Mixing it with $(runtime_dotnet_root) can confuse which SDK runs; remove the packages if you switch."
  done
  return 0
}

# Remove one item as printed by runtime_dotnet_items: "sdk 8.0.404" or
# "Microsoft.NETCore.App 8.0.11".
runtime_dotnet_remove() {
  local kind="$1" version="$2" root path channel users fw known=0
  runtime_valid_dotnet_version "$version" || { runtime_fail "Invalid .NET version: $version"; return; }
  root="$(runtime_dotnet_root)"
  if [[ "$kind" == sdk ]]; then
    path="$root/sdk/$version"
  else
    for fw in "${runtime_dotnet_frameworks[@]}"; do [[ "$kind" == "$fw" ]] && known=1; done
    (( known )) || { runtime_fail "Unknown .NET item: $kind (use sdk, Microsoft.NETCore.App or Microsoft.AspNetCore.App)"; return; }
    path="$root/shared/$kind/$version"
  fi
  [[ -d "$path" ]] || { runtime_fail ".NET $kind $version is not installed."; return; }
  if [[ "$kind" != sdk ]]; then
    channel="${version%.*}"
    # Only block when this is the last runtime of a channel an app relies on.
    local others
    others="$(find "$root/shared/$kind" -mindepth 1 -maxdepth 1 -type d -name "$channel.*" ! -name "$version" | head -n1)"
    users="$(runtime_apps_using dotnet "$channel")"
    if [[ -z "$others" && -n "$users" ]]; then
      runtime_fail ".NET $channel is used by: ${users//$'\n'/, }. Assign those apps another version first."; return
    fi
  fi
  runtime_sudo rm -rf -- "$path" || return
  opsforge_audit "runtime-remove:dotnet:$kind:$version" success
  opsforge_success "Removed .NET $kind $version."
}

# Pin the SDK used by `dotnet` commands run in DIR (and below) with global.json.
runtime_dotnet_pin_sdk() {
  local dir="$1" version="$2"
  runtime_valid_dotnet_version "$version" || { runtime_fail "Invalid .NET SDK version: $version"; return; }
  [[ -d "$(runtime_dotnet_root)/sdk/$version" ]] || { runtime_fail ".NET SDK $version is not installed."; return; }
  [[ -d "$dir" ]] || { runtime_fail "Directory not found: $dir"; return; }
  if [[ -f "$dir/global.json" ]]; then
    jq --arg v "$version" '.sdk = ((.sdk // {}) + {version: $v, rollForward: "latestPatch"})' "$dir/global.json" > "$dir/global.json.tmp" &&
      mv -f -- "$dir/global.json.tmp" "$dir/global.json" || return
  else
    jq -n --arg v "$version" '{sdk: {version: $v, rollForward: "latestPatch"}}' > "$dir/global.json" || return
  fi
  opsforge_success "Pinned .NET SDK $version in $dir/global.json"
}

# --- systemd apps -------------------------------------------------------------

runtime_systemd_version() { systemctl --version 2>/dev/null | awk 'NR==1 {print $2}'; }

# Print the drop-in for RUNTIME VERSION.
runtime_dropin_content() {
  local runtime="$1" version="$2" dir path sd_version
  case "$runtime" in
    node) dir="$(runtime_node_root)/v$version/bin";;
    dotnet) dir="$(runtime_dotnet_root)";;
    *) return 2;;
  esac
  path="$dir:$(runtime_default_path)"
  printf '# Managed by OpsForge: runtime %s %s. Changes are overwritten.\n[Service]\n' "$runtime" "$version"
  printf 'Environment="PATH=%s"\n' "$path"
  [[ "$runtime" != dotnet ]] || printf 'Environment="DOTNET_ROOT=%s"\n' "$dir"
  # systemd 250+ also resolves a bare ExecStart= command (node, dotnet) on this path.
  sd_version="$(runtime_systemd_version)"
  if [[ "$sd_version" =~ ^[0-9]+$ ]] && (( sd_version >= 250 )); then printf 'ExecSearchPath=%s\n' "$path"; fi
}

runtime_dropin_file() { printf '%s/%s.service.d/opsforge-runtime.conf' "$(runtime_systemd_dir)" "$1"; }

# Assign RUNTIME VERSION to the registered app in FILE. Node takes an exact
# installed version; .NET takes a channel (8.0) because a framework-dependent
# app always runs on the newest installed patch of the major it targets.
runtime_app_assign() {
  local f="$1" runtime="$2" version="${3#v}" name hosting service dropin
  [[ -f "$f" ]] || { runtime_fail "Application file not found: $f"; return; }
  name="$(yq -r '.name' < "$f")"; hosting="$(yq -r '.hosting_type // ""' < "$f")"
  service="$(yq -r '.deployment.service_name // .name' < "$f")"
  [[ "$hosting" == systemd ]] || { runtime_fail "$name is hosted with $hosting; runtimes apply to systemd apps (containers bring their own)."; return; }
  opsforge_require_safe_name "$service" || return
  case "$runtime" in
    node)
      runtime_valid_node_version "$version" || { runtime_fail "Invalid Node.js version: $version (use an exact installed version)"; return; }
      runtime_node_installed "$version" || { runtime_fail "Node.js $version is not installed."; return; };;
    dotnet)
      [[ "$version" =~ ^[0-9]+\.[0-9]+$ ]] || { runtime_fail "Invalid .NET channel: $version (use major.minor, such as 8.0)"; return; }
      runtime_dotnet_has_channel "$version" || { runtime_fail "No .NET $version runtime is installed."; return; };;
    *) runtime_fail "Unknown runtime: $runtime (use node or dotnet)"; return;;
  esac
  dropin="$(runtime_dropin_file "$service")"
  runtime_sudo mkdir -p "$(dirname -- "$dropin")" || return
  runtime_dropin_content "$runtime" "$version" | runtime_sudo tee "$dropin" >/dev/null || return
  runtime_sudo chmod 644 "$dropin" || return
  opsforge_yaml_update ".runtime = {\"name\": \"$runtime\", \"version\": \"$version\"}" "$f" || return
  runtime_systemd_reload
  opsforge_audit "runtime-assign:$name:$runtime:$version" success
  opsforge_success "$name now runs on $runtime $version. Restart it to apply."
}

runtime_app_unassign() {
  local f="$1" name service dropin
  [[ -f "$f" ]] || { runtime_fail "Application file not found: $f"; return; }
  name="$(yq -r '.name' < "$f")"; service="$(yq -r '.deployment.service_name // .name' < "$f")"
  opsforge_require_safe_name "$service" || return
  dropin="$(runtime_dropin_file "$service")"
  if [[ -f "$dropin" ]]; then
    runtime_sudo rm -f -- "$dropin" || return
    runtime_sudo rmdir -- "$(dirname -- "$dropin")" 2>/dev/null || true
  fi
  opsforge_yaml_update 'del(.runtime)' "$f" || return
  runtime_systemd_reload
  opsforge_audit "runtime-unassign:$name" success
  opsforge_success "$name no longer pins a runtime. Restart it to apply."
}

runtime_systemd_reload() {
  [[ "${OPFORGE_SYSTEMD_RELOAD:-1}" == 1 ]] || return 0
  command -v systemctl >/dev/null 2>&1 || return 0
  runtime_sudo systemctl daemon-reload || opsforge_warn 'systemctl daemon-reload failed; run it before restarting the app.'
}

runtime_app_file() {
  local app="$1" f
  opsforge_require_safe_name "$app" || return
  f="$OPFORGE_CONFIG_DIR/applications/$app.yml"
  [[ -f "$f" ]] || { runtime_fail "Application not registered: $app"; return; }
  printf '%s' "$f"
}

runtime_list() {
  printf 'Node.js (%s)\n' "$(runtime_node_root)"; runtime_node_list
  printf '\n.NET (%s)\n' "$(runtime_dotnet_root)"; runtime_dotnet_list
}

# --- Non-interactive command: opsforge runtime ... ---------------------------

runtime_usage() {
  cat <<'USAGE'
Usage:
  opsforge runtime list
  opsforge runtime install node [lts|latest|22|22.11.0]
  opsforge runtime install dotnet [8.0|9.0|LTS|STS|VERSION] [sdk|aspnetcore|dotnet]
  opsforge runtime remove node VERSION
  opsforge runtime remove dotnet sdk|Microsoft.NETCore.App|Microsoft.AspNetCore.App VERSION
  opsforge runtime default node VERSION
  opsforge runtime pin-sdk DIRECTORY VERSION
  opsforge runtime use APP node VERSION | APP dotnet CHANNEL
  opsforge runtime unuse APP
USAGE
}

runtime_cli() {
  local cmd="${1:-}" f; shift || true
  case "$cmd:${1:-}" in
    list:*) runtime_list;;
    install:node) runtime_node_install "${2:-lts}";;
    install:dotnet) runtime_dotnet_install "${2:-LTS}" "${3:-sdk}";;
    remove:node) [[ -n "${2:-}" ]] || { runtime_usage >&2; return 2; }; runtime_node_remove "$2";;
    remove:dotnet) [[ -n "${3:-}" ]] || { runtime_usage >&2; return 2; }; runtime_dotnet_remove "$2" "$3";;
    default:node) [[ -n "${2:-}" ]] || { runtime_usage >&2; return 2; }; runtime_node_set_default "$2";;
    pin-sdk:*) [[ -n "${2:-}" ]] || { runtime_usage >&2; return 2; }; runtime_dotnet_pin_sdk "$1" "$2";;
    use:*) [[ -n "${3:-}" ]] || { runtime_usage >&2; return 2; }; f="$(runtime_app_file "$1")" || return; runtime_app_assign "$f" "$2" "$3";;
    unuse:*) [[ -n "${1:-}" ]] || { runtime_usage >&2; return 2; }; f="$(runtime_app_file "$1")" || return; runtime_app_unassign "$f";;
    help:*|:*) runtime_usage;;
    *) runtime_usage >&2; return 2;;
  esac
}

# --- Interactive menu ---------------------------------------------------------

runtime_pick_systemd_app() {
  local f names=()
  while IFS= read -r f; do
    [[ "$(yq -r '.hosting_type // ""' < "$f")" == systemd ]] && names+=("$(basename "$f" .yml)")
  done < <(find "$OPFORGE_CONFIG_DIR/applications" -maxdepth 1 -type f -name '*.yml' | sort)
  ((${#names[@]})) || { ui_error 'No systemd applications registered.'; return 1; }
  ui_choose 'Select application' "${names[@]}"
}

runtime_menu_assign() {
  local app f runtime version choices=()
  app="$(runtime_pick_systemd_app)" || return
  f="$OPFORGE_CONFIG_DIR/applications/$app.yml"
  runtime="$(ui_choose "Runtime for $app" node dotnet 'No pinned runtime')" || return
  case "$runtime" in
    node) mapfile -t choices < <(runtime_node_versions)
          ((${#choices[@]})) || { ui_error 'Install a Node.js version first.'; return 1; }
          version="$(ui_choose 'Node.js version' "${choices[@]}")" || return;;
    dotnet) mapfile -t choices < <(runtime_dotnet_items | awk '$1 == "Microsoft.NETCore.App" {split($2, p, "."); print p[1] "." p[2]}' | sort -uV)
            ((${#choices[@]})) || { ui_error 'Install a .NET runtime first.'; return 1; }
            version="$(ui_choose '.NET channel' "${choices[@]}")" || return;;
    *) runtime_app_unassign "$f"; return;;
  esac
  runtime_app_assign "$f" "$runtime" "$version"
}

runtime_menu_node_install() {
  local spec
  spec="$(ui_input 'Node.js version (lts, latest, 22 or 22.11.0)' 'lts')" || return
  runtime_node_install "${spec:-lts}"
}

# Pick an installed Node.js version, then run FN VERSION.
runtime_menu_node_pick() {
  local header="$1" fn="$2" item choices=()
  mapfile -t choices < <(runtime_node_versions)
  ((${#choices[@]})) || { ui_error 'No Node.js versions installed.'; return 1; }
  item="$(ui_choose "$header" "${choices[@]}")" || return
  "$fn" "$item"
}

runtime_menu_node_remove_confirmed() { ui_confirm "Remove Node.js $1?" || return "$UI_BACK"; runtime_node_remove "$1"; }

runtime_menu_dotnet_install() {
  local kind spec
  kind="$(ui_choose 'What to install' sdk aspnetcore dotnet)" || return
  spec="$(ui_input 'Channel or version (8.0, 9.0, LTS, STS or exact)' 'LTS')" || return
  runtime_dotnet_install "${spec:-LTS}" "$kind"
}

runtime_menu_dotnet_remove() {
  local item choices=()
  mapfile -t choices < <(runtime_dotnet_items)
  ((${#choices[@]})) || { ui_error 'No .NET SDKs or runtimes installed.'; return 1; }
  item="$(ui_choose 'Remove .NET item' "${choices[@]}")" || return
  ui_confirm "Remove .NET $item?" || return "$UI_BACK"
  runtime_dotnet_remove "${item%% *}" "${item#* }"
}

runtime_menu_dotnet_pin() {
  local item dir choices=()
  mapfile -t choices < <(runtime_dotnet_items | awk '$1 == "sdk" {print $2}')
  ((${#choices[@]})) || { ui_error 'No .NET SDKs installed.'; return 1; }
  item="$(ui_choose 'SDK version' "${choices[@]}")" || return
  dir="$(ui_input 'Directory to pin (writes global.json)' '/opt/apps/')" || return
  runtime_dotnet_pin_sdk "$dir" "$item"
}

runtimes_menu() {
  local c
  while true; do
    c="$(UI_MENU_INTRO="$(runtime_list)" ui_menu 'Runtimes' 'Install Node.js' 'Set default Node.js' 'Remove Node.js' \
      'Install .NET' 'Remove .NET item' 'Pin .NET SDK for a directory' 'Assign runtime to a systemd app')" || return 0
    case "$c" in
      'Install Node.js') ui_action "$c" runtime_menu_node_install;;
      'Set default Node.js') ui_action "$c" runtime_menu_node_pick 'Default Node.js version' runtime_node_set_default;;
      'Remove Node.js') ui_action "$c" runtime_menu_node_pick 'Remove Node.js version' runtime_menu_node_remove_confirmed;;
      'Install .NET') ui_action "$c" runtime_menu_dotnet_install;;
      'Remove .NET item') ui_action "$c" runtime_menu_dotnet_remove;;
      'Pin .NET SDK for a directory') ui_action "$c" runtime_menu_dotnet_pin;;
      'Assign runtime to a systemd app') ui_action "$c" runtime_menu_assign;;
    esac
  done
}
