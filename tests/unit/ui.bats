#!/usr/bin/env bats
# Console navigation: Esc/Back go back, the main menu exits, cancelled steps do not pause.
# Gum is replaced by a stub that records its arguments.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TEST_TMP="$(mktemp -d)"
  export OPSFORGE_ROOT="$ROOT" GUM_LOG="$TEST_TMP/gum.log" STUB_RC=0 STUB_CHOICE='' STUB_VALUE='' NO_COLOR=1
  mkdir -p "$TEST_TMP/bin"
  cat > "$TEST_TMP/bin/gum" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GUM_LOG"
case "$1" in
  style) printf '%s\n' "${@: -1}";;
  choose) [[ "$STUB_RC" == 0 ]] || exit "$STUB_RC"; printf '%s\n' "$STUB_CHOICE";;
  input) [[ "$STUB_RC" == 0 ]] || exit "$STUB_RC"; printf '%s\n' "$STUB_VALUE";;
  confirm) exit "$STUB_RC";;
esac
STUB
  chmod +x "$TEST_TMP/bin/gum"
  export PATH="$TEST_TMP/bin:$PATH"
  source "$ROOT/core/logger.sh"
  source "$ROOT/core/executor.sh"
  source "$ROOT/ui/ui.sh"
  ui_pause() { echo paused >> "$TEST_TMP/pause.log"; }
}

teardown() {
  rm -rf "$TEST_TMP"
}

@test "menu prints the chosen item" {
  STUB_CHOICE='Databases'
  run ui_menu 'Home' 'Applications' 'Databases'
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = 'Databases' ]
}

@test "Esc in a menu returns the back status" {
  STUB_RC=1
  run ui_menu 'Home' 'Applications'
  [ "$status" -eq "$UI_BACK" ]
}

@test "the Back item returns the back status" {
  UI_TRAIL=('Applications'); STUB_CHOICE="$UI_BACK_LABEL"
  run ui_menu 'Applications' 'List applications'
  [ "$status" -eq "$UI_BACK" ]
}

@test "the main menu offers Exit and a submenu offers Back, with matching Esc hints" {
  STUB_CHOICE='x'
  run ui_menu 'Home' 'Applications'
  grep -q "Applications $UI_EXIT_LABEL" "$GUM_LOG"
  [[ "$output" == *'esc exit'* ]]
  UI_TRAIL=('Applications')
  run ui_menu 'Applications' 'List applications'
  grep -q "List applications $UI_BACK_LABEL" "$GUM_LOG"
  [[ "$output" == *'esc back'* ]]
}

@test "Esc in a text prompt returns the back status" {
  STUB_RC=1
  run ui_input 'Host' '127.0.0.1'
  [ "$status" -eq "$UI_BACK" ]
}

@test "text prompts prefill the suggested value" {
  STUB_VALUE='db.local'
  run ui_input 'Host' '127.0.0.1'
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = 'db.local' ]
  grep -q -- '--value 127.0.0.1' "$GUM_LOG"
}

@test "an action cancelled with Esc returns to the menu without pausing" {
  cancelled() { ui_input 'Name' '' >/dev/null || return; echo 'should not run'; }
  STUB_RC=1
  run ui_action 'Register' cancelled
  [ "$status" -eq 0 ]
  [[ "$output" != *'should not run'* ]]
  [ ! -f "$TEST_TMP/pause.log" ]
}

@test "a failed action reports the failure and pauses" {
  failing() { return 3; }
  run ui_action 'Test' failing
  [ "$status" -eq 0 ]
  [[ "$output" == *'exit status 3'* ]]
  grep -q paused "$TEST_TMP/pause.log"
}

@test "answering No to a confirmation is a cancel, not a failure" {
  stop_it() { ui_confirm 'Stop web?' || return "$UI_BACK"; echo stopped; }
  STUB_RC=1
  run ui_action 'Stop' stop_it
  [ "$status" -eq 0 ]
  [[ "$output" != *stopped* ]]
  [ ! -f "$TEST_TMP/pause.log" ]
}

@test "breadcrumb follows nested screens" {
  inner() { ui_breadcrumb 'Create backup'; }
  run ui_open 'Backup & restore' inner
  [ "$output" = 'Home › Backup & restore › Create backup' ]
  [ "${#UI_TRAIL[@]}" -eq 0 ]
}

@test "module menus use ui_menu and no longer add their own Back item" {
  run grep -rnE "'Back'\)|Back\) return" "$ROOT/modules"
  [ "$status" -ne 0 ]
  for f in "$ROOT"/modules/*/*.sh; do
    if grep -q '_menu() {' "$f" && ! grep -q 'monitoring_menu' "$f"; then grep -q 'ui_menu ' "$f"; fi
  done
}
