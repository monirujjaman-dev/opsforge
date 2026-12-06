#!/usr/bin/env bash
# Terminal UI helpers built on Gum.
#
# Navigation rules used everywhere in the console:
#   - Esc (or the "Back" item) goes back one level; at the main menu it exits.
#   - Ctrl+C at any prompt quits OpsForge.
#   - Prompts return UI_BACK when the user goes back, so callers can `|| return`
#     and ui_action knows not to report an error or pause for a cancelled step.
#
# Everything drawn around a prompt goes to stderr: menus and pickers run inside
# command substitutions, where stdout carries the selected value.

UI_BACK=10
UI_BACK_LABEL='← Back'
UI_EXIT_LABEL='✕ Exit'
UI_ACCENT=212
UI_MUTED=244
UI_TRAIL=()

# Gum's own key help differs between versions; OpsForge prints one consistent
# hint line instead. Older Gum releases ignore these variables.
export GUM_CHOOSE_SHOW_HELP=false GUM_INPUT_SHOW_HELP=false GUM_CONFIRM_SHOW_HELP=false GUM_WRITE_SHOW_HELP=false
export GUM_CHOOSE_CURSOR='❯ ' GUM_CHOOSE_HEIGHT=14
export GUM_CHOOSE_HEADER_FOREGROUND=$UI_ACCENT GUM_INPUT_HEADER_FOREGROUND=$UI_ACCENT
export GUM_INPUT_PROMPT='❯ ' GUM_INPUT_PROMPT_FOREGROUND=$UI_ACCENT GUM_INPUT_CURSOR_FOREGROUND=$UI_ACCENT
export GUM_CONFIRM_PROMPT_FOREGROUND=$UI_ACCENT GUM_CONFIRM_SELECTED_BACKGROUND=$UI_ACCENT

ui_color() { if [[ -n "${NO_COLOR:-}" ]]; then printf '%s' "$2"; else printf '\033[38;5;%sm%s\033[0m' "$1" "$2"; fi; }
ui_dim() { ui_color "$UI_MUTED" "$*"; }

# Map a Gum exit status to OpsForge navigation: 0 stays 0, Ctrl+C (130) quits
# the console, anything else (Esc) means "back".
ui_nav_status() {
  local rc="$1"
  ((rc == 0)) && return 0
  if ((rc == 130)) && [[ "${UI_QUIT_ON_INTERRUPT:-0}" == 1 ]]; then kill -USR1 "$$" 2>/dev/null || true; fi
  return "$UI_BACK"
}

# One dim line of key hints, e.g. ui_hints '↑/↓ move' 'enter select' 'esc back'.
ui_hints() {
  local IFS=$'\x1f' line
  line="$*"; line="${line//$'\x1f'/  •  }"
  printf '  %s\n' "$(ui_dim "$line")" >&2
}

ui_breadcrumb() {
  local crumbs=('Home' "${UI_TRAIL[@]}") title="${1:-}" IFS=$'\x1f' line
  [[ -z "$title" || "$title" == "${crumbs[-1]}" ]] || crumbs+=("$title")
  line="${crumbs[*]}"; printf '%s' "${line//$'\x1f'/ › }"
}

# Clear the screen and draw the title bar plus breadcrumb for the current screen.
ui_header() {
  local title="${1:-}" version
  version="$(<"$OPSFORGE_ROOT/VERSION")"
  clear >&2 2>/dev/null || true
  gum style --border rounded --border-foreground "$UI_ACCENT" --padding '0 2' \
    "$(gum style --bold --foreground "$UI_ACCENT" 'OpsForge') $(ui_dim "v$version  ·  Linux infrastructure console")" >&2
  printf '  %s\n\n' "$(ui_breadcrumb "$title")" >&2
}

# Enter a sub-screen: the title is added to the breadcrumb while fn runs.
ui_open() {
  local title="$1" rc=0; shift
  UI_TRAIL+=("$title")
  "$@" || rc=$?
  unset 'UI_TRAIL[-1]'
  return "$rc"
}

# Full-screen menu. Prints the chosen item; returns UI_BACK on Esc or Back.
# Usage: choice="$(ui_menu 'Title' 'Item 1' 'Item 2')" || return
ui_menu() {
  local title="$1" back="$UI_BACK_LABEL" esc='esc back' choice rc=0; shift
  ((${#UI_TRAIL[@]})) || { back="$UI_EXIT_LABEL"; esc='esc exit'; }
  ui_header "$title"
  [[ -z "${UI_MENU_INTRO:-}" ]] || printf '%s\n' "$UI_MENU_INTRO" >&2
  [[ -z "${UI_MENU_INTRO:-}" ]] || printf '\n' >&2
  ui_hints '↑/↓ move' 'enter select' "$esc" 'ctrl+c quit'
  choice="$(gum choose --header "${UI_MENU_PROMPT:-$title}" "$@" "$back")" || rc=$?
  ui_nav_status "$rc" || return
  [[ "$choice" != "$back" ]] || return "$UI_BACK"
  printf '%s' "$choice"
}

# Replace the hint line above a finished prompt with a one-line record of the
# answer, so a multi-step form reads as a summary of what was entered.
ui_answered() {
  local label="${1%%[(,]*}"; label="${label%"${label##*[![:space:]]}"}"; label="${label%[?:]}"
  printf '\033[1A\033[2K' >&2
  printf '  %s %s %s\n' "$(ui_color 42 '✓')" "$(ui_dim "$label:")" "$2" >&2
}

# Inline picker used inside an action (no screen clear).
ui_choose() {
  local choice rc=0
  ui_hints '↑/↓ move' 'enter select' 'esc back'
  choice="$(gum choose --header "$1" "${@:2}")" || rc=$?
  ui_nav_status "$rc" || return
  ui_answered "$1" "$choice"
  printf '%s' "$choice"
}

# Text prompt. The second argument is a suggested value the user can accept
# with Enter or edit; pass '' for an empty field.
ui_input() {
  local value rc=0
  ui_hints 'enter accept' 'esc back'
  value="$(gum input --header "$1" --value "${2:-}" --placeholder "" --width 72)" || rc=$?
  ui_nav_status "$rc" || return
  ui_answered "$1" "${value:-(empty)}"
  printf '%s' "$value"
}

# Hidden text prompt for secrets; the answer is never echoed or recorded.
ui_password() {
  local value rc=0
  ui_hints 'enter accept' 'esc back'
  value="$(gum input --password --header "$1" --placeholder "" --width 72)" || rc=$?
  ui_nav_status "$rc" || return
  ui_answered "$1" '(hidden)'
  printf '%s' "$value"
}

ui_write() {
  local value rc=0
  ui_hints 'ctrl+d save' 'esc back'
  value="$(gum write --header "$1")" || rc=$?
  ui_nav_status "$rc" || return
  ui_answered "$1" '(saved)'
  printf '%s' "$value"
}

# Yes/No question; defaults to No. Esc answers No.
ui_confirm() {
  local rc=0
  ui_hints '←/→ choose' 'enter confirm' 'esc cancel'
  opsforge_confirm "$1" || rc=$?
  if ((rc == 0)); then ui_answered "$1" 'yes'; else ui_answered "$1" 'no'; fi
  return "$rc"
}

ui_pause() {
  printf '\n' >&2
  ui_hints 'press any key to go back'
  read -r -s -n 1 _ </dev/tty 2>/dev/null || read -r -s -n 1 _ || true
}

# Run one menu action on its own screen, then wait for a key so its output
# stays readable. A step cancelled with Esc returns straight to the menu.
# Usage: ui_action 'Screen title' command [args...]
ui_action() {
  local title="$1" rc=0; shift
  ui_header "$title"
  "$@" || rc=$?
  ((rc == UI_BACK)) && return 0
  if ((rc == 130)); then ui_info 'Stopped.' >&2; elif ((rc != 0)); then ui_error "The action did not complete (exit status $rc)."; fi
  ui_pause
}

# Interactive session: Ctrl+C inside a Gum prompt quits the console (see
# ui_nav_status); Ctrl+C while a command runs (e.g. following logs) only stops
# that command and returns to the menu.
ui_session_begin() {
  UI_QUIT_ON_INTERRUPT=1
  trap 'ui_session_end; exit 0' USR1
  trap 'printf "\n"' INT
}
ui_session_end() { UI_QUIT_ON_INTERRUPT=0; trap - INT USR1; clear >&2 2>/dev/null || true; ui_goodbye; }
ui_goodbye() { printf '\n%s\n' "$(ui_dim 'Goodbye from OpsForge.')" >&2; }

ui_error() { gum style --foreground 196 "✗ $*" >&2; }
ui_success() { gum style --foreground 42 "✓ $*"; }
ui_info() { gum style --foreground 39 "• $*"; }
ui_require_gum() { command -v gum >/dev/null 2>&1 || { printf 'Gum is required for interactive mode.\n'; return 1; }; }
