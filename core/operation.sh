#!/usr/bin/env bash
opsforge_operation_start() {
  local kind="$1" target="$2"; local id; id="$(opsforge_id)"
  mkdir -p "$OPFORGE_DATA_DIR/operations"
  printf '{"id":"%s","kind":"%s","target":"%s","status":"running","started_at":"%s"}\n' \
    "$id" "$kind" "$target" "$(opsforge_timestamp)" > "$OPFORGE_DATA_DIR/operations/$id.json"
  printf '%s' "$id"
}
opsforge_operation_finish() {
  local id="$1" status="$2" detail="${3:-}"
  local file="$OPFORGE_DATA_DIR/operations/$id.json"
  [[ -f "$file" ]] || return 1
  jq --arg status "$status" --arg finished "$(opsforge_timestamp)" --arg detail "$detail" \
    '.status=$status | .finished_at=$finished | .detail=$detail' "$file" > "$file.tmp"
  mv "$file.tmp" "$file"
  opsforge_audit "operation:$id" "$status"
}
opsforge_with_lock() {
  local lock_name="$1"; shift
  opsforge_require_safe_name "$lock_name" || return
  local lock_file="$OPFORGE_DATA_DIR/state/$lock_name.lock"
  exec {lock_fd}>"$lock_file"
  if ! flock -n "$lock_fd"; then opsforge_error "Another $lock_name operation is already running."; return 75; fi
  "$@"
}
