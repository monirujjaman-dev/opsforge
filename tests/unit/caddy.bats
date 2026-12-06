#!/usr/bin/env bats
# Caddy reverse proxy: per-application site snippets, validation with
# rollback, and reload. caddy, systemctl and sudo are stubbed; the Caddy
# config directory is a temp dir.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TEST_TMP="$(mktemp -d)"
  export OPSFORGE_ROOT="$ROOT" OPFORGE_CONFIG_DIR="$TEST_TMP/config" OPFORGE_DATA_DIR="$TEST_TMP/data" OPFORGE_LOG_DIR="$TEST_TMP/log"
  export OPFORGE_CADDY_DIR="$TEST_TMP/caddy" CALLS="$TEST_TMP/calls.log" STUB_VALIDATE_RC=0 STUB_ACTIVE=0
  mkdir -p "$OPFORGE_CONFIG_DIR/applications" "$OPFORGE_DATA_DIR" "$OPFORGE_LOG_DIR" "$TEST_TMP/bin" "$OPFORGE_CADDY_DIR"
  : > "$OPFORGE_LOG_DIR/opsforge.log"; : > "$OPFORGE_LOG_DIR/audit.log"

  cat > "$TEST_TMP/bin/caddy" <<'STUB'
#!/usr/bin/env bash
printf 'caddy %s\n' "$*" >> "$CALLS"
if [[ "$1" == validate ]]; then
  # Record what the main Caddyfile and the sites looked like at validation.
  cat "$OPFORGE_CADDY_DIR"/sites/*.caddy > "$OPFORGE_CADDY_DIR/validated.txt" 2>/dev/null
  exit "$STUB_VALIDATE_RC"
fi
STUB
  cat > "$TEST_TMP/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "$CALLS"
[[ "$1" == is-active ]] && exit "$STUB_ACTIVE"
exit 0
STUB
  chmod +x "$TEST_TMP/bin/"*
  export PATH="$TEST_TMP/bin:$PATH"

  source "$ROOT/core/common.sh"
  source "$ROOT/core/logger.sh"
  source "$ROOT/core/config.sh"
  source "$ROOT/core/executor.sh"
  ui_success() { printf 'OK %s\n' "$*"; }
  ui_info() { printf '%s\n' "$*"; }
  source "$ROOT/modules/proxy/caddy.sh"
  opsforge_sudo() { "$@"; }
  # Record registration updates instead of depending on a particular yq.
  opsforge_yaml_update() { printf 'yaml %s domain=%s port=%s file=%s\n' "$1" "${OPSFORGE_DOMAIN:-}" "${OPSFORGE_PORT:-}" "$2" >> "$CALLS"; }

  printf 'name: shop\nhosting_type: dockerfile\n' > "$OPFORGE_CONFIG_DIR/applications/shop.yml"
}

# `! cmd` does not fail a bats test, so negative checks go through this.
refute() { if "$@"; then echo "expected failure: $*" >&2; return 1; fi; }

teardown() {
  rm -rf "$TEST_TMP"
}

@test "domains are validated" {
  caddy_valid_domain app.example.com
  caddy_valid_domain a-b.c.example.co.uk
  refute caddy_valid_domain example
  refute caddy_valid_domain '*.example.com'
  refute caddy_valid_domain 'https://example.com'
  refute caddy_valid_domain 'example.com:443'
  refute caddy_valid_domain 'example.com/path'
  refute caddy_valid_domain 'example.com {'
  refute caddy_valid_domain '-bad.example.com'
  refute caddy_valid_domain ''
}

@test "ports are validated" {
  caddy_valid_port 1
  caddy_valid_port 65535
  refute caddy_valid_port 0
  refute caddy_valid_port 65536
  refute caddy_valid_port abc
  refute caddy_valid_port ''
}

@test "the site block proxies the domain to the local port" {
  run caddy_render_site shop shop.example.com 8080
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\nshop.example.com {\n'* ]]
  [[ "$output" == *'reverse_proxy 127.0.0.1:8080'* ]]
}

@test "publishing writes the site, imports it, validates, starts Caddy and records the domain" {
  STUB_ACTIVE=3
  run caddy_site_publish shop shop.example.com 8080
  [ "$status" -eq 0 ]
  grep -q 'reverse_proxy 127.0.0.1:8080' "$OPFORGE_CADDY_DIR/sites/shop.caddy"
  grep -qxF "import $OPFORGE_CADDY_DIR/sites/*.caddy" "$OPFORGE_CADDY_DIR/Caddyfile"
  grep -q "caddy validate --config $OPFORGE_CADDY_DIR/Caddyfile --adapter caddyfile" "$CALLS"
  grep -q 'systemctl enable --now caddy' "$CALLS"
  grep -q 'domain=shop.example.com port=8080' "$CALLS"
  grep -q 'caddy-site:shop result=success' "$OPFORGE_LOG_DIR/audit.log"
}

@test "publishing reloads Caddy when it is already running" {
  run caddy_site_publish shop shop.example.com 8080
  [ "$status" -eq 0 ]
  grep -q 'systemctl reload caddy' "$CALLS"
  refute grep -q 'enable --now' "$CALLS"
}

@test "the import line is added once and the existing Caddyfile is kept" {
  printf ':80 {\n\trespond "hi"\n}\n' > "$OPFORGE_CADDY_DIR/Caddyfile"
  caddy_site_publish shop shop.example.com 8080
  caddy_site_publish shop shop2.example.com 8080
  [ "$(grep -cxF "import $OPFORGE_CADDY_DIR/sites/*.caddy" "$OPFORGE_CADDY_DIR/Caddyfile")" -eq 1 ]
  grep -q 'respond "hi"' "$OPFORGE_CADDY_DIR/Caddyfile"
  [ -f "$OPFORGE_CADDY_DIR/Caddyfile.opsforge.bak" ]
}

@test "a rejected change restores the previous site and does not reload" {
  caddy_site_publish shop shop.example.com 8080
  : > "$CALLS"
  STUB_VALIDATE_RC=1
  run caddy_site_publish shop new.example.com 9090
  [ "$status" -ne 0 ]
  grep -q 'new.example.com' "$OPFORGE_CADDY_DIR/validated.txt"
  grep -q '^shop.example.com {' "$OPFORGE_CADDY_DIR/sites/shop.caddy"
  [ ! -e "$OPFORGE_CADDY_DIR/sites/shop.caddy.opsforge.bak" ]
  refute grep -q 'systemctl reload' "$CALLS"
  refute grep -q '^yaml' "$CALLS"
}

@test "a rejected first site leaves no file behind" {
  STUB_VALIDATE_RC=1
  run caddy_site_publish shop shop.example.com 8080
  [ "$status" -ne 0 ]
  [ ! -e "$OPFORGE_CADDY_DIR/sites/shop.caddy" ]
  grep -q 'caddy-site:shop result=failed' "$OPFORGE_LOG_DIR/audit.log"
}

@test "bad input never reaches the Caddy directory" {
  run caddy_site_publish shop 'evil.com {' 8080
  [ "$status" -eq 2 ]
  run caddy_site_publish shop shop.example.com 99999
  [ "$status" -eq 2 ]
  run caddy_site_publish '../etc' shop.example.com 8080
  [ "$status" -ne 0 ]
  run caddy_site_publish ghost ghost.example.com 8080
  [ "$status" -eq 1 ]
  [ ! -d "$OPFORGE_CADDY_DIR/sites" ] || [ -z "$(ls -A "$OPFORGE_CADDY_DIR/sites")" ]
}

@test "unpublishing removes the site, reloads and clears the domain" {
  caddy_site_publish shop shop.example.com 8080
  : > "$CALLS"
  run caddy_site_unpublish shop
  [ "$status" -eq 0 ]
  [ ! -e "$OPFORGE_CADDY_DIR/sites/shop.caddy" ]
  grep -q 'systemctl reload caddy' "$CALLS"
  grep -q '^yaml .deployment.domain = ""' "$CALLS"
}

@test "listing shows each served application" {
  caddy_site_publish shop shop.example.com 8080
  run caddy_sites_list
  [ "$status" -eq 0 ]
  [[ "$output" == *shop*https://shop.example.com*127.0.0.1:8080* ]]
}

@test "publishing requires Caddy to be installed" {
  caddy_installed() { return 1; }
  local rc=0
  caddy_site_publish shop shop.example.com 8080 2>/dev/null || rc=$?
  [ "$rc" -eq 127 ]
}

@test "installing Caddy uses the installer's shared code, then imports the sites" {
  caddy_installed() { return 1; }
  mkdir -p "$TEST_TMP/root/core"
  printf 'deps_install_caddy() { echo deps_install_caddy >> "$CALLS"; }\n' > "$TEST_TMP/root/core/deps.sh"
  OPSFORGE_ROOT="$TEST_TMP/root"
  run caddy_install
  [ "$status" -eq 0 ]
  grep -q '^deps_install_caddy' "$CALLS"
  grep -q 'import' "$OPFORGE_CADDY_DIR/Caddyfile"
  grep -q "systemctl enable --now caddy" "$CALLS"
}

@test "a failed Caddy install is reported" {
  caddy_installed() { return 1; }
  mkdir -p "$TEST_TMP/root/core"
  printf 'deps_install_caddy() { return 1; }\n' > "$TEST_TMP/root/core/deps.sh"
  OPSFORGE_ROOT="$TEST_TMP/root"
  run caddy_install
  [ "$status" -eq 1 ]
  [[ "$output" == *"Caddy installation failed"* ]]
}
