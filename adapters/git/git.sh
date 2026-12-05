#!/usr/bin/env bash
git_adapter_clone() { git clone -- "$1" "$2"; }
git_adapter_pull_ff() { local dir=$1 remote=${2:-origin} branch=${3:-}; [[ -d "$dir/.git" ]] || return 2; [[ -z "$(git -C "$dir" status --porcelain)" ]] || return 3; if [[ -n "$branch" ]]; then git -C "$dir" fetch "$remote" "$branch" && git -C "$dir" checkout "$branch" && git -C "$dir" pull --ff-only "$remote" "$branch"; else git -C "$dir" pull --ff-only; fi; }
