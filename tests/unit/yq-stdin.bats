#!/usr/bin/env bats
# The snap build of yq is confined by AppArmor and cannot open files under
# hidden directories such as ~/.config/opsforge: it prints
# "Error: open <path>: permission denied" even when run as root.
# OpsForge must therefore feed YAML to yq on stdin. The yq stub below behaves
# like the snap: any path argument fails, stdin works.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TEST_TMP="$(mktemp -d)"
  mkdir -p "$TEST_TMP/bin"
  cat > "$TEST_TMP/bin/yq" <<'STUB'
#!/usr/bin/env bash
# Usage seen in OpsForge: yq [-r|-e] EXPR [FILE]
args=("$@"); [[ "${args[0]}" == -* ]] && args=("${args[@]:1}")
expr="${args[0]}"
if [[ -n "${args[1]:-}" && "${args[1]}" != - ]]; then
  printf 'Error: open %s: permission denied\n' "${args[1]}" >&2; exit 1
fi
input="$(cat)"
case "$expr" in
  .|'. // ""') printf '%s\n' "$input" ;;
  '.schedule.enabled = '*)
    value="${expr##* }"
    printf '%s\n' "$input" | sed "s/^  enabled: .*/  enabled: $value/" ;;
  *) key="${expr#.}"; key="${key%% *}"
     printf '%s\n' "$input" | sed -n "s/^${key}: *//p" | head -1 ;;
esac
STUB
  chmod +x "$TEST_TMP/bin/yq"
  export PATH="$TEST_TMP/bin:$PATH"
  export OPFORGE_CONFIG_DIR="$TEST_TMP/.config/opsforge"
  mkdir -p "$OPFORGE_CONFIG_DIR/applications" "$OPFORGE_CONFIG_DIR/backups"

  source "$ROOT/core/common.sh"
  source "$ROOT/core/logger.sh"
  source "$ROOT/core/config.sh"
  ui_header() { printf '%s\n' "$1"; }
  ui_pause() { :; }
  source "$ROOT/modules/applications/applications.sh"

  printf 'name: my-portfolio\ntype: node\nhosting_type: dockerfile\n' > "$OPFORGE_CONFIG_DIR/applications/my-portfolio.yml"
  chmod 600 "$OPFORGE_CONFIG_DIR/applications/my-portfolio.yml"
}

teardown() {
  rm -rf "$TEST_TMP"
}

@test "the yq stub rejects a path argument, as the snap does" {
  run yq -r '.name' "$OPFORGE_CONFIG_DIR/applications/my-portfolio.yml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"permission denied"* ]]
}

@test "listing applications works with a confined yq" {
  run applications_list
  [ "$status" -eq 0 ]
  [[ "$output" != *"permission denied"* ]]
  [[ "$output" == *my-portfolio*dockerfile*node* ]]
}

@test "opsforge_yaml_get reads through stdin" {
  run opsforge_yaml_get '.hosting_type' "$OPFORGE_CONFIG_DIR/applications/my-portfolio.yml"
  [ "$status" -eq 0 ]
  [ "$output" = dockerfile ]
}

@test "opsforge_yaml_update rewrites a file in place and keeps it private" {
  local pf="$OPFORGE_CONFIG_DIR/backups/nightly.yml"
  printf 'name: nightly\nschedule:\n  enabled: false\n' > "$pf"
  run opsforge_yaml_update '.schedule.enabled = true' "$pf"
  [ "$status" -eq 0 ]
  grep -q '^  enabled: true$' "$pf"
  [ "$(stat -c %a "$pf")" = 600 ]
}

@test "opsforge_yaml_update leaves the file alone when yq fails" {
  local pf="$OPFORGE_CONFIG_DIR/backups/broken.yml"
  printf 'name: broken\n' > "$pf"
  yq() { return 1; }
  run opsforge_yaml_update '.schedule.enabled = true' "$pf"
  [ "$status" -ne 0 ]
  [ "$(cat "$pf")" = 'name: broken' ]
}

@test "no module passes a file path to yq" {
  # yq may only read from stdin (`< file`) or `-` (stdin).
  run grep -rnE "\byq (-[a-zA-Z]+ )*('[^']*'|\"[^\"]*\") \"" "$ROOT/core" "$ROOT/modules" "$ROOT/adapters" "$ROOT/scripts"
  [ "$status" -eq 1 ]
  run grep -rnE '\byq -i\b' "$ROOT/core" "$ROOT/modules" "$ROOT/adapters" "$ROOT/scripts"
  [ "$status" -eq 1 ]
}
