#!/usr/bin/env bash
git_menu() {
  while true; do local c url dest branch; c="$(ui_choose 'Git management' 'Clone repository' 'Inspect repository' 'Pull current branch' 'Back')" || return
    case "$c" in
      'Clone repository') url="$(ui_input 'Repository URL (prefer SSH)' '')" || continue; dest="$(ui_input 'Destination directory' '')" || continue; [[ -n "$url" && -n "$dest" ]] || continue; mkdir -p "$(dirname "$dest")"; git clone -- "$url" "$dest";;
      'Inspect repository') dest="$(ui_input 'Repository directory' '')" || continue; [[ -d "$dest/.git" ]] || { ui_error 'Not a Git repository.'; continue; }; git -C "$dest" status --short --branch; git -C "$dest" log -5 --oneline;;
      'Pull current branch') dest="$(ui_input 'Repository directory' '')" || continue; [[ -d "$dest/.git" ]] || { ui_error 'Not a Git repository.'; continue; }; git -C "$dest" status --porcelain | grep -q . && { ui_error 'Working tree is not clean; commit/stash changes first.'; continue; }; git -C "$dest" pull --ff-only;;
      Back) return;;
    esac
    ui_pause
  done
}
