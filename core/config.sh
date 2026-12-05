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
opsforge_yaml_get() { yq -r "$1 // \"\"" "$2"; }
opsforge_validate_yaml() { yq -e '.' "$1" >/dev/null; }
opsforge_config_list() {
  find "$OPFORGE_CONFIG_DIR" -maxdepth 2 -type f -name '*.yml' -o -name '*.yaml' | sort
}
