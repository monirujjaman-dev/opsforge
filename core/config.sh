#!/usr/bin/env bash
opsforge_config_init() {
  if [[ ! -f "$OPFORGE_CONFIG" ]]; then
    cat > "$OPFORGE_CONFIG" <<'YAML'
version: 1
ui:
  color: true
operations:
  default_timeout_seconds: 3600
security:
  require_confirmation: true
  allow_root_interactive: false
YAML
    chmod 600 "$OPFORGE_CONFIG"
  fi
}
# yq always reads YAML from stdin, never from a path argument. The snap build
# of yq is confined by AppArmor and cannot open files in hidden directories
# such as ~/.config, which fails with "open ...: permission denied" even as root.
opsforge_yaml_get() { yq -r "$1 // \"\"" < "$2"; }
opsforge_validate_yaml() { yq -e '.' < "$1" >/dev/null; }
# In-place update: yq's own in-place flag opens the file itself.
opsforge_yaml_update() {
  local expr="$1" file="$2" out
  out="$(yq "$expr" < "$file")" || return
  printf '%s\n' "$out" | opsforge_atomic_write "$file"
}
opsforge_config_list() {
  find "$OPFORGE_CONFIG_DIR" -maxdepth 2 -type f -name '*.yml' -o -name '*.yaml' | sort
}
