#!/usr/bin/env bash
# Caddy reverse proxy: serve registered applications on a domain with
# automatic HTTPS. Caddy runs in the background as the `caddy` systemd
# service from the distribution package. OpsForge owns one snippet per
# application in $OPFORGE_CADDY_DIR/sites/<app>.caddy, imported by the main
# Caddyfile. Every change is validated before Caddy reloads, and a failed
# validation restores the previous files.

OPFORGE_CADDY_DIR="${OPFORGE_CADDY_DIR:-/etc/caddy}"
OPFORGE_CADDY_SERVICE="${OPFORGE_CADDY_SERVICE:-caddy}"
caddy_apps_dir="${OPFORGE_CONFIG_DIR:-}/applications"

caddy_file() { printf '%s/Caddyfile' "$OPFORGE_CADDY_DIR"; }
caddy_sites_dir() { printf '%s/sites' "$OPFORGE_CADDY_DIR"; }
caddy_site_file() { printf '%s/%s.caddy' "$(caddy_sites_dir)" "$1"; }
caddy_import_line() { printf 'import %s/*.caddy' "$(caddy_sites_dir)"; }

caddy_installed() { command -v caddy >/dev/null 2>&1; }

# A hostname such as app.example.com. Wildcards, ports, schemes and paths
# are refused so the value can be written into a Caddyfile verbatim.
caddy_valid_domain() {
  local d="$1"
  (( ${#d} <= 253 )) || return 1
  [[ "$d" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z][a-zA-Z0-9-]{0,61}[a-zA-Z0-9]$ ]]
}

caddy_valid_port() { [[ "$1" =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }

# Print the site block for one application.
caddy_render_site() {
  local name="$1" domain="$2" port="$3"
  cat <<CADDY
# Managed by OpsForge for application "$name". Changes here are overwritten.
$domain {
	encode zstd gzip
	reverse_proxy 127.0.0.1:$port
	log
}
CADDY
}

caddy_validate() {
  opsforge_sudo caddy validate --config "$(caddy_file)" --adapter caddyfile
}

caddy_reload() {
  opsforge_run caddy-reload opsforge_sudo systemctl reload "$OPFORGE_CADDY_SERVICE"
}

# Make sure the main Caddyfile imports the sites directory. A fresh package
# install ships a demo site on :80; it is kept, since removing it is the
# administrator's call.
caddy_ensure_import() {
  local cf line
  cf="$(caddy_file)"; line="$(caddy_import_line)"
  opsforge_sudo mkdir -p "$(caddy_sites_dir)" || return
  if opsforge_sudo test -f "$cf" && opsforge_sudo grep -qxF "$line" "$cf"; then return 0; fi
  if opsforge_sudo test -f "$cf"; then
    opsforge_sudo cp -p -- "$cf" "$cf.opsforge.bak" || return
    printf '\n# Sites managed by OpsForge\n%s\n' "$line" | opsforge_sudo tee -a "$cf" >/dev/null
  else
    printf '# Sites managed by OpsForge\n%s\n' "$line" | opsforge_sudo tee "$cf" >/dev/null
  fi
}

# Install a candidate snippet (or remove the site when the candidate is
# empty), validate, reload. Roll back on failure.
caddy_apply_site() {
  local name="$1" candidate="$2" site backup="" rc=0
  site="$(caddy_site_file "$name")"
  caddy_ensure_import || { opsforge_error 'Could not update the main Caddyfile.'; return 1; }
  if opsforge_sudo test -f "$site"; then
    backup="$site.opsforge.bak"
    opsforge_sudo cp -p -- "$site" "$backup" || return
  fi
  if [[ -n "$candidate" ]]; then
    opsforge_sudo install -m 0644 -- "$candidate" "$site" || return
  else
    opsforge_sudo rm -f -- "$site" || return
  fi
  if ! caddy_validate; then
    opsforge_error 'Caddy rejected the new configuration; the previous one was restored.'
    if [[ -n "$backup" ]]; then opsforge_sudo mv -f -- "$backup" "$site"; else opsforge_sudo rm -f -- "$site"; fi
    opsforge_audit "caddy-site:$name" failed
    return 1
  fi
  if caddy_service_active; then
    caddy_reload || rc=$?
  else
    opsforge_run caddy-start opsforge_sudo systemctl enable --now "$OPFORGE_CADDY_SERVICE" || rc=$?
  fi
  [[ -z "$backup" ]] || opsforge_sudo rm -f -- "$backup"
  if ((rc)); then opsforge_audit "caddy-site:$name" failed; else opsforge_audit "caddy-site:$name" success; fi
  return "$rc"
}

caddy_service_active() { systemctl is-active --quiet "$OPFORGE_CADDY_SERVICE"; }

# Serve an application: NAME DOMAIN PORT. Records the domain and port in the
# application's registration.
caddy_site_publish() {
  local name="$1" domain="$2" port="$3" f tmp rc=0
  opsforge_require_safe_name "$name" || return
  caddy_valid_domain "$domain" || { opsforge_error "Invalid domain: $domain"; return 2; }
  caddy_valid_port "$port" || { opsforge_error "Invalid port: $port"; return 2; }
  caddy_installed || { opsforge_error 'Caddy is not installed. Install it from the Caddy menu first.'; return 127; }
  f="$caddy_apps_dir/$name.yml"
  [[ -f "$f" ]] || { opsforge_error "Application not registered: $name"; return 1; }
  tmp="$(mktemp)"
  caddy_render_site "$name" "$domain" "$port" > "$tmp"
  caddy_apply_site "$name" "$tmp" || rc=$?
  rm -f -- "$tmp"
  ((rc == 0)) || return "$rc"
  # strenv keeps the domain a string; env parses the validated port as a number.
  OPSFORGE_DOMAIN="$domain" OPSFORGE_PORT="$((10#$port))" opsforge_yaml_update \
    '.deployment.domain = strenv(OPSFORGE_DOMAIN) | .deployment.port = env(OPSFORGE_PORT)' "$f"
}

caddy_site_unpublish() {
  local name="$1" f
  opsforge_require_safe_name "$name" || return
  opsforge_sudo test -f "$(caddy_site_file "$name")" || { opsforge_error "$name is not served by Caddy."; return 1; }
  caddy_apply_site "$name" "" || return
  f="$caddy_apps_dir/$name.yml"
  [[ ! -f "$f" ]] || opsforge_yaml_update '.deployment.domain = ""' "$f"
}

caddy_site_exists() { [[ -f "$(caddy_site_file "$1")" ]]; }

caddy_site_domain() { sed -n 's/^\([^#[:space:]][^[:space:]]*\) {$/\1/p' "$1" | head -1; }

caddy_sites_list() {
  local s found=0 name domain upstream
  for s in "$(caddy_sites_dir)"/*.caddy; do
    [[ -f "$s" ]] || continue
    found=1
    name="$(basename "$s" .caddy)"
    domain="$(caddy_site_domain "$s")"
    upstream="$(sed -n 's/^[[:space:]]*reverse_proxy \(.*\)$/\1/p' "$s" | head -1)"
    printf '%-24s https://%-36s -> %s\n' "$name" "$domain" "$upstream"
  done
  (( found )) || echo 'No applications are served by Caddy.'
}

caddy_install() {
  if caddy_installed; then opsforge_info "Caddy is already installed: $(caddy version 2>/dev/null | head -1)"; return 0; fi
  local key list
  if command -v apt-get >/dev/null 2>&1; then
    key=/usr/share/keyrings/caddy-stable-archive-keyring.gpg
    list=/etc/apt/sources.list.d/caddy-stable.list
    opsforge_sudo apt-get install -y debian-keyring debian-archive-keyring apt-transport-https curl gnupg || return
    curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | opsforge_sudo gpg --dearmor --yes -o "$key" || return
    curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' | opsforge_sudo tee "$list" >/dev/null || return
    opsforge_sudo chmod o+r "$key" "$list"
    opsforge_sudo apt-get update && opsforge_sudo apt-get install -y caddy || return
  elif command -v dnf >/dev/null 2>&1; then
    opsforge_sudo dnf install -y 'dnf-command(copr)' || return
    opsforge_sudo dnf copr enable -y @caddy/caddy && opsforge_sudo dnf install -y caddy || return
  else
    opsforge_error 'Automatic Caddy install supports apt and dnf. See https://caddyserver.com/docs/install'
    return 1
  fi
  caddy_ensure_import || return
  opsforge_run caddy-start opsforge_sudo systemctl enable --now "$OPFORGE_CADDY_SERVICE" || return
  opsforge_audit caddy-install success
  ui_success 'Caddy is installed and running in the background.'
}

# Pick an application and ask for its domain and port, defaulting to what is
# registered.
caddy_publish_interactive() {
  local f name domain port
  f="$(applications_select_file)" || return
  name="$(basename "$f" .yml)"
  domain="$(opsforge_yaml_get '.deployment.domain' "$f")"
  port="$(opsforge_yaml_get '.deployment.port' "$f")"
  domain="$(ui_input "Domain for $name (its DNS must point to this server)" "${domain:-app.example.com}")" || return
  [[ -n "$domain" ]] || domain="$(opsforge_yaml_get '.deployment.domain' "$f")"
  port="$(ui_input "Port $name listens on at 127.0.0.1" "${port:-3000}")" || return
  [[ -n "$port" ]] || port="$(opsforge_yaml_get '.deployment.port' "$f")"
  caddy_site_publish "$name" "$domain" "$port" && ui_success "$name is served at https://$domain"
}

caddy_unpublish_interactive() {
  local names=() s n
  for s in "$(caddy_sites_dir)"/*.caddy; do [[ -f "$s" ]] && names+=("$(basename "$s" .caddy)"); done
  ((${#names[@]})) || { ui_error 'No applications are served by Caddy.'; return 1; }
  n="$(ui_choose 'Stop serving which application?' "${names[@]}")" || return
  ui_confirm "Remove the Caddy site for $n? The application keeps running." || return "$UI_BACK"
  caddy_site_unpublish "$n" && ui_success "Caddy no longer serves $n."
}

caddy_logs_interactive() {
  local names=('Caddy service') s n domain
  for s in "$(caddy_sites_dir)"/*.caddy; do [[ -f "$s" ]] && names+=("$(basename "$s" .caddy)"); done
  n="$(ui_choose 'Which logs?' "${names[@]}")" || return
  if [[ "$n" == 'Caddy service' ]]; then
    journalctl -u "$OPFORGE_CADDY_SERVICE" -n 200 --no-pager
  else
    # Access logs go to the journal as JSON, one line per request.
    domain="$(caddy_site_domain "$(caddy_site_file "$n")")"
    journalctl -u "$OPFORGE_CADDY_SERVICE" -n 5000 --no-pager -o cat | grep -F "\"host\":\"$domain\"" | tail -n 100
  fi
}

caddy_menu() {
  while true; do
    local c
    c="$(ui_menu 'Domains & HTTPS (Caddy)' 'Serve an application on a domain' 'Stop serving an application' 'List served applications' 'Validate and reload' 'Service status' 'View logs' 'Install Caddy')" || return 0
    case "$c" in
      'Serve an application on a domain') ui_action "$c" caddy_publish_interactive;;
      'Stop serving an application') ui_action "$c" caddy_unpublish_interactive;;
      'List served applications') ui_action "$c" caddy_sites_list;;
      'Validate and reload') ui_action "$c" caddy_validate_reload;;
      'Service status') ui_action "$c" systemctl status --no-pager "$OPFORGE_CADDY_SERVICE";;
      'View logs') ui_action "$c" caddy_logs_interactive;;
      'Install Caddy') ui_action "$c" caddy_install;;
    esac
  done
}

caddy_validate_reload() { caddy_validate && caddy_reload && ui_success 'Caddy reloaded.'; }
