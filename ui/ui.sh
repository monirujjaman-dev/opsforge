#!/usr/bin/env bash
ui_choose() { gum choose --header "$1" --cursor.foreground 212 --selected.foreground 212 "${@:2}"; }
ui_input() { gum input --header "$1" --placeholder "${2:-}"; }
ui_write() { gum write --header "$1"; }
ui_confirm() { opsforge_confirm "$1"; }
ui_pause() { printf '\n'; read -r -p 'Press Enter to continue...' _; }
ui_header() { clear 2>/dev/null || true; gum style --border rounded --padding '0 2' --border-foreground 212 "$(cat "$OPSFORGE_ROOT/VERSION" | xargs printf 'OpsForge %s')" "$1"; }
ui_error() { gum style --foreground 196 "ERROR: $*"; }
ui_success() { gum style --foreground 42 "✓ $*"; }
ui_info() { gum style --foreground 39 "$*"; }
ui_require_gum() { command -v gum >/dev/null 2>&1 || { printf 'Gum is required for interactive mode.\n'; return 1; }; }
