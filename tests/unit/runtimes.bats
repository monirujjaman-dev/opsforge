#!/usr/bin/env bats
# Runtime management (.NET and Node.js) with a stubbed curl, fake Node.js
# release tarballs, a fake dotnet-install.sh and every root under a temp dir.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TEST_TMP="$(mktemp -d)"
  export OPSFORGE_ROOT="$ROOT" OPFORGE_CONFIG_DIR="$TEST_TMP/config" OPFORGE_DATA_DIR="$TEST_TMP/data" OPFORGE_LOG_DIR="$TEST_TMP/log"
  export OPFORGE_NODE_ROOT="$TEST_TMP/node" OPFORGE_DOTNET_ROOT="$TEST_TMP/dotnet" OPFORGE_RUNTIME_BIN_DIR="$TEST_TMP/usr-local-bin"
  export OPFORGE_SYSTEMD_DIR="$TEST_TMP/systemd" OPFORGE_DOTNET_ETC="$TEST_TMP/etc-dotnet" OPFORGE_SYSTEMD_RELOAD=0 OPFORGE_RUNTIME_SUDO=0
  export OPFORGE_NODE_MIRROR="https://stub.invalid/dist" OPFORGE_DOTNET_INSTALL_URL="https://stub.invalid/dotnet-install.sh"
  export OPFORGE_NODE_ARCH=x86_64 OPFORGE_NODE_INDEX_FILE="$TEST_TMP/index.json"
  export STUB_WEB="$TEST_TMP/web" DOTNET_INSTALL_LOG="$TEST_TMP/dotnet-install.log"
  mkdir -p "$OPFORGE_CONFIG_DIR/applications" "$OPFORGE_DATA_DIR" "$OPFORGE_LOG_DIR" "$TEST_TMP/bin" "$STUB_WEB/dist"

  # curl [-fsSL --retry N] [-o FILE] URL: serve files from $STUB_WEB.
  cat > "$TEST_TMP/bin/curl" <<'STUB'
#!/usr/bin/env bash
out=""; url=""
while (($#)); do case "$1" in -o) out="$2"; shift;; --retry) shift;; -*) ;; *) url="$1";; esac; shift; done
file="$STUB_WEB/${url#https://stub.invalid/}"
[[ -f "$file" ]] || exit 22
if [[ -n "$out" ]]; then cp -- "$file" "$out"; else cat -- "$file"; fi
STUB
  chmod +x "$TEST_TMP/bin/curl"
  export PATH="$TEST_TMP/bin:$PATH"

  cat > "$OPFORGE_NODE_INDEX_FILE" <<'JSON'
[
  {"version":"v25.0.0-rc.1","lts":false,"files":["linux-x64","linux-arm64"]},
  {"version":"v24.2.0","lts":false,"files":["linux-x64","linux-arm64"]},
  {"version":"v22.12.0","lts":"Jod","files":["linux-x64","linux-arm64"]},
  {"version":"v22.11.0","lts":"Jod","files":["linux-x64","linux-arm64"]},
  {"version":"v20.18.1","lts":"Iron","files":["linux-x64"]}
]
JSON

  source "$ROOT/core/common.sh"
  source "$ROOT/core/logger.sh"
  source "$ROOT/core/config.sh"
  source "$ROOT/core/executor.sh"
  source "$ROOT/modules/runtimes/runtimes.sh"
  runtime_systemd_version() { printf '%s' "${STUB_SYSTEMD_VERSION:-255}"; }
}

teardown() { rm -rf -- "$TEST_TMP"; }

# Publish a fake Node.js release VERSION for linux-x64 on the stub mirror.
publish_node() {
  local v="$1" name="node-v$1-linux-x64" build="$TEST_TMP/build"
  mkdir -p "$build/$name/bin" "$STUB_WEB/dist/v$v"
  for t in node npm npx corepack; do printf '#!/bin/sh\necho %s-%s\n' "$t" "$v" > "$build/$name/bin/$t"; chmod +x "$build/$name/bin/$t"; done
  tar -cJf "$STUB_WEB/dist/v$v/$name.tar.xz" -C "$build" "$name"
  (cd "$STUB_WEB/dist/v$v" && sha256sum "$name.tar.xz" > SHASUMS256.txt)
  rm -rf -- "$build"
}

# Mikefarah yq is needed where the app profile is read and rewritten.
require_yq() { yq --version 2>/dev/null | grep -q mikefarah || skip 'needs mikefarah yq v4'; }

register_app() {
  printf 'name: %s\nhosting_type: %s\ndeployment:\n  service_name: %s\n' "$1" "${2:-systemd}" "$1" > "$OPFORGE_CONFIG_DIR/applications/$1.yml"
}

fake_dotnet() {
  local d
  for d in "$@"; do mkdir -p "$OPFORGE_DOTNET_ROOT/$d"; done
}

# --- Node.js version resolution ---------------------------------------------

@test "node: lts resolves to the newest LTS release" {
  run runtime_node_resolve lts
  [ "$status" -eq 0 ]; [ "$output" = 22.12.0 ]
}

@test "node: latest skips prereleases" {
  run runtime_node_resolve latest
  [ "$status" -eq 0 ]; [ "$output" = 24.2.0 ]
}

@test "node: major and major.minor resolve to the newest match" {
  run runtime_node_resolve 22
  [ "$output" = 22.12.0 ]
  run runtime_node_resolve 22.11
  [ "$output" = 22.11.0 ]
  run runtime_node_resolve v20.18.1
  [ "$output" = 20.18.1 ]
}

@test "node: 2 does not match 22 or 24" {
  run runtime_node_resolve 2
  [ "$status" -ne 0 ]
}

@test "node: releases without a build for this CPU are skipped" {
  OPFORGE_NODE_ARCH=aarch64 run runtime_node_resolve 20
  [ "$status" -ne 0 ]; [[ "$output" == *"linux-arm64"* ]]
}

@test "node: invalid version specs are rejected" {
  run runtime_node_resolve '22;rm -rf /'
  [ "$status" -ne 0 ]; [[ "$output" == *"Invalid Node.js version"* ]]
}

# --- Node.js install, default, remove --------------------------------------

@test "node: first install verifies, extracts and becomes the default" {
  publish_node 22.12.0
  run runtime_node_install 22
  [ "$status" -eq 0 ]
  [ -x "$OPFORGE_NODE_ROOT/v22.12.0/bin/node" ]
  [ "$(readlink "$OPFORGE_NODE_ROOT/current")" = v22.12.0 ]
  [ "$("$OPFORGE_RUNTIME_BIN_DIR/node")" = node-22.12.0 ]
  [ "$("$OPFORGE_RUNTIME_BIN_DIR/npm")" = npm-22.12.0 ]
}

@test "node: a second install keeps the existing default" {
  publish_node 22.12.0; publish_node 20.18.1
  runtime_node_install 22
  run runtime_node_install 20
  [ "$status" -eq 0 ]
  [ "$(runtime_node_default)" = 22.12.0 ]
  [ "$(runtime_node_versions | tr '\n' ' ')" = "20.18.1 22.12.0 " ]
}

@test "node: installing an installed version is a no-op" {
  publish_node 22.12.0
  runtime_node_install 22.12.0
  run runtime_node_install 22.12.0
  [ "$status" -eq 0 ]; [[ "$output" == *"already installed"* ]]
}

@test "node: a checksum mismatch installs nothing" {
  publish_node 22.12.0
  printf '%064d  node-v22.12.0-linux-x64.tar.xz\n' 0 > "$STUB_WEB/dist/v22.12.0/SHASUMS256.txt"
  run runtime_node_install 22
  [ "$status" -ne 0 ]; [[ "$output" == *"Checksum verification failed"* ]]
  [ ! -e "$OPFORGE_NODE_ROOT/v22.12.0" ]
}

@test "node: a missing archive in SHASUMS256.txt installs nothing" {
  publish_node 22.12.0
  : > "$STUB_WEB/dist/v22.12.0/SHASUMS256.txt"
  run runtime_node_install 22
  [ "$status" -ne 0 ]
  [ ! -e "$OPFORGE_NODE_ROOT/v22.12.0" ]
}

@test "node: set default switches current and the command links" {
  publish_node 22.12.0; publish_node 20.18.1
  runtime_node_install 22; runtime_node_install 20
  run runtime_node_set_default 20.18.1
  [ "$status" -eq 0 ]
  [ "$("$OPFORGE_RUNTIME_BIN_DIR/node")" = node-20.18.1 ]
  run runtime_node_list
  [[ "$output" == *"20.18.1 (default)"* ]]
}

@test "node: set default refuses a version that is not installed" {
  run runtime_node_set_default 18.0.0
  [ "$status" -ne 0 ]; [[ "$output" == *"not installed"* ]]
}

@test "node: remove refuses the default and removes others" {
  publish_node 22.12.0; publish_node 20.18.1
  runtime_node_install 22; runtime_node_install 20
  run runtime_node_remove 22.12.0
  [ "$status" -ne 0 ]; [[ "$output" == *"is the default"* ]]
  run runtime_node_remove 20.18.1
  [ "$status" -eq 0 ]
  [ ! -e "$OPFORGE_NODE_ROOT/v20.18.1" ]
}

@test "node: remove refuses a version an app is pinned to" {
  require_yq
  publish_node 22.12.0; publish_node 20.18.1
  runtime_node_install 22; runtime_node_install 20
  register_app api
  runtime_app_assign "$OPFORGE_CONFIG_DIR/applications/api.yml" node 20.18.1
  run runtime_node_remove 20.18.1
  [ "$status" -ne 0 ]; [[ "$output" == *"used by: api"* ]]
  [ -d "$OPFORGE_NODE_ROOT/v20.18.1" ]
}

# --- .NET -------------------------------------------------------------------

@test "dotnet: lists SDKs and runtimes from the shared root" {
  fake_dotnet sdk/8.0.404 sdk/9.0.100 shared/Microsoft.NETCore.App/8.0.11 shared/Microsoft.AspNetCore.App/8.0.11
  run runtime_dotnet_items
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "sdk 8.0.404" ]
  [ "${lines[1]}" = "sdk 9.0.100" ]
  [ "${lines[2]}" = "Microsoft.NETCore.App 8.0.11" ]
  [ "${lines[3]}" = "Microsoft.AspNetCore.App 8.0.11" ]
}

publish_dotnet_install() {
  cat > "$STUB_WEB/dotnet-install.sh" <<'STUB'
printf '%s\n' "$*" >> "$DOTNET_INSTALL_LOG"
dir=""; while (($#)); do [[ "$1" == --install-dir ]] && dir="$2"; shift; done
mkdir -p "$dir"; printf '#!/bin/sh\n' > "$dir/dotnet"; chmod +x "$dir/dotnet"
STUB
}

@test "dotnet: install passes channel, runtime and install dir to dotnet-install.sh" {
  publish_dotnet_install
  run runtime_dotnet_install 8.0 aspnetcore
  [ "$status" -eq 0 ]
  [ "$(cat "$DOTNET_INSTALL_LOG")" = "--install-dir $OPFORGE_DOTNET_ROOT --no-path --channel 8.0 --runtime aspnetcore" ]
  [ "$(readlink "$OPFORGE_RUNTIME_BIN_DIR/dotnet")" = "$OPFORGE_DOTNET_ROOT/dotnet" ]
  [ "$(cat "$OPFORGE_DOTNET_ETC/install_location")" = "$OPFORGE_DOTNET_ROOT" ]
}

@test "dotnet: an exact SDK version uses --version" {
  publish_dotnet_install
  run runtime_dotnet_install 9.0.100 sdk
  [ "$status" -eq 0 ]
  [ "$(cat "$DOTNET_INSTALL_LOG")" = "--install-dir $OPFORGE_DOTNET_ROOT --no-path --version 9.0.100" ]
}

@test "dotnet: install keeps a dotnet command that points elsewhere" {
  publish_dotnet_install
  mkdir -p "$OPFORGE_RUNTIME_BIN_DIR"; ln -s /usr/lib/dotnet/dotnet "$OPFORGE_RUNTIME_BIN_DIR/dotnet"
  run runtime_dotnet_install LTS sdk
  [ "$status" -eq 0 ]; [[ "$output" == *"points elsewhere"* ]]
  [ "$(readlink "$OPFORGE_RUNTIME_BIN_DIR/dotnet")" = /usr/lib/dotnet/dotnet ]
}

@test "dotnet: install rejects bad kinds and channels before downloading" {
  run runtime_dotnet_install 8.0 windowsdesktop
  [ "$status" -ne 0 ]; [[ "$output" == *"Unknown .NET install kind"* ]]
  run runtime_dotnet_install '8.0; reboot' sdk
  [ "$status" -ne 0 ]; [[ "$output" == *"Invalid .NET channel"* ]]
  [ ! -e "$DOTNET_INSTALL_LOG" ]
}

@test "dotnet: remove deletes one SDK" {
  fake_dotnet sdk/8.0.404 sdk/9.0.100
  run runtime_dotnet_remove sdk 8.0.404
  [ "$status" -eq 0 ]
  [ ! -e "$OPFORGE_DOTNET_ROOT/sdk/8.0.404" ]; [ -d "$OPFORGE_DOTNET_ROOT/sdk/9.0.100" ]
}

@test "dotnet: remove rejects unknown frameworks and path tricks" {
  fake_dotnet sdk/8.0.404
  run runtime_dotnet_remove ../.. 8.0.404
  [ "$status" -ne 0 ]
  run runtime_dotnet_remove sdk ../8.0.404
  [ "$status" -ne 0 ]
  [ -d "$OPFORGE_DOTNET_ROOT/sdk/8.0.404" ]
}

@test "dotnet: remove keeps the last runtime of a channel an app uses" {
  require_yq
  fake_dotnet shared/Microsoft.NETCore.App/8.0.10 shared/Microsoft.NETCore.App/8.0.11
  register_app api
  runtime_app_assign "$OPFORGE_CONFIG_DIR/applications/api.yml" dotnet 8.0
  run runtime_dotnet_remove Microsoft.NETCore.App 8.0.10
  [ "$status" -eq 0 ]
  run runtime_dotnet_remove Microsoft.NETCore.App 8.0.11
  [ "$status" -ne 0 ]; [[ "$output" == *"used by: api"* ]]
  [ -d "$OPFORGE_DOTNET_ROOT/shared/Microsoft.NETCore.App/8.0.11" ]
}

@test "dotnet: pin-sdk writes global.json and keeps other keys" {
  fake_dotnet sdk/8.0.404
  mkdir -p "$TEST_TMP/app"
  printf '{"msbuild-sdks":{"X":"1.0"}}\n' > "$TEST_TMP/app/global.json"
  run runtime_dotnet_pin_sdk "$TEST_TMP/app" 8.0.404
  [ "$status" -eq 0 ]
  [ "$(jq -r '.sdk.version' "$TEST_TMP/app/global.json")" = 8.0.404 ]
  [ "$(jq -r '.["msbuild-sdks"].X' "$TEST_TMP/app/global.json")" = 1.0 ]
  run runtime_dotnet_pin_sdk "$TEST_TMP/app" 9.0.100
  [ "$status" -ne 0 ]
}

# --- systemd apps -----------------------------------------------------------

@test "systemd: node drop-in puts the version first on PATH" {
  run runtime_dropin_content node 22.12.0
  [[ "$output" == *"Environment=\"PATH=$OPFORGE_NODE_ROOT/v22.12.0/bin:/usr/local/sbin"* ]]
  [[ "$output" == *"ExecSearchPath=$OPFORGE_NODE_ROOT/v22.12.0/bin:"* ]]
}

@test "systemd: dotnet drop-in sets DOTNET_ROOT; old systemd gets no ExecSearchPath" {
  STUB_SYSTEMD_VERSION=249 run runtime_dropin_content dotnet 8.0
  [[ "$output" == *"Environment=\"DOTNET_ROOT=$OPFORGE_DOTNET_ROOT\""* ]]
  [[ "$output" != *ExecSearchPath* ]]
}

@test "systemd: assign writes the drop-in and records the runtime; unassign undoes both" {
  require_yq
  publish_node 22.12.0; runtime_node_install 22
  register_app api
  f="$OPFORGE_CONFIG_DIR/applications/api.yml"
  run runtime_app_assign "$f" node 22.12.0
  [ "$status" -eq 0 ]
  grep -q "v22.12.0/bin" "$OPFORGE_SYSTEMD_DIR/api.service.d/opsforge-runtime.conf"
  [ "$(yq -r '.runtime.name + " " + .runtime.version' < "$f")" = "node 22.12.0" ]
  run runtime_app_unassign "$f"
  [ "$status" -eq 0 ]
  [ ! -e "$OPFORGE_SYSTEMD_DIR/api.service.d/opsforge-runtime.conf" ]
  [ "$(yq -r '.runtime // "none"' < "$f")" = none ]
}

@test "systemd: assign refuses container apps and missing runtimes" {
  require_yq
  register_app web docker-compose
  run runtime_app_assign "$OPFORGE_CONFIG_DIR/applications/web.yml" node 22.12.0
  [ "$status" -ne 0 ]; [[ "$output" == *"systemd apps"* ]]
  register_app api
  run runtime_app_assign "$OPFORGE_CONFIG_DIR/applications/api.yml" node 22.12.0
  [ "$status" -ne 0 ]; [[ "$output" == *"not installed"* ]]
  run runtime_app_assign "$OPFORGE_CONFIG_DIR/applications/api.yml" dotnet 8.0
  [ "$status" -ne 0 ]; [[ "$output" == *"No .NET 8.0 runtime"* ]]
  [ ! -e "$OPFORGE_SYSTEMD_DIR/api.service.d" ]
}

# --- CLI ----------------------------------------------------------------------

@test "cli: unknown subcommands print usage and exit 2" {
  run runtime_cli frobnicate
  [ "$status" -eq 2 ]; [[ "$output" == *"opsforge runtime list"* ]]
  run runtime_cli remove node
  [ "$status" -eq 2 ]
}

@test "cli: opsforge.sh runtime list works without the interactive tools" {
  publish_node 22.12.0
  run bash "$ROOT/opsforge.sh" runtime install node 22
  [ "$status" -eq 0 ]
  run bash "$ROOT/opsforge.sh" runtime list
  [ "$status" -eq 0 ]; [[ "$output" == *"22.12.0 (default)"* ]]
}

@test "cli: opsforge help runtime and runtime --help show the runtime commands" {
  run bash "$ROOT/opsforge.sh" help runtime
  [ "$status" -eq 0 ]; [[ "$output" == *"opsforge runtime use APP"* ]]
  run bash "$ROOT/opsforge.sh" runtime --help
  [ "$status" -eq 0 ]; [[ "$output" == *"opsforge runtime use APP"* ]]
}
