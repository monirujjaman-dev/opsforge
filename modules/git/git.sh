#!/usr/bin/env bash
git_menu() {
  while true; do local c; c="$(ui_menu 'Git repositories' 'Clone repository' 'Inspect repository' 'Pull current branch')" || return 0
    case "$c" in
      'Clone repository') ui_action "$c" git_clone_interactive;;
      'Inspect repository') ui_action "$c" git_inspect_interactive;;
      'Pull current branch') ui_action "$c" git_pull_interactive;;
    esac
  done
}
git_clone_interactive() {
  local url dest
  url="$(ui_input 'Repository URL (prefer SSH)' '')" || return; dest="$(ui_input 'Destination directory' '')" || return
  [[ -n "$url" && -n "$dest" ]] || { ui_error 'Both a repository URL and a destination directory are required.'; return 2; }
  mkdir -p "$(dirname "$dest")"; git clone -- "$url" "$dest"
}
git_inspect_interactive() {
  local dest
  dest="$(ui_input 'Repository directory' '')" || return
  [[ -d "$dest/.git" ]] || { ui_error 'Not a Git repository.'; return 2; }
  git -C "$dest" status --short --branch; git -C "$dest" log -5 --oneline
}
git_pull_interactive() {
  local dest
  dest="$(ui_input 'Repository directory' '')" || return
  [[ -d "$dest/.git" ]] || { ui_error 'Not a Git repository.'; return 2; }
  if git -C "$dest" status --porcelain | grep -q .; then ui_error 'Working tree is not clean; commit/stash changes first.'; return 2; fi
  git -C "$dest" pull --ff-only
}
