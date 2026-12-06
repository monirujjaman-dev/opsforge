#!/usr/bin/env bash
# Server security: firewall (UFW or firewalld), Fail2Ban, SSH port and root login.
#
# Lockout safety rules followed throughout this file:
#   - The firewall is never enabled before every SSH port (and the port of the
#     current session) is allowed, and an SSH port can't be blocked or removed.
#   - An SSH port change opens the new port in SELinux, the firewall and
#     Fail2Ban first, validates the config with `sshd -t`, and keeps the old
#     port listening until the user confirms that a new connection works.
#   - Root login is only disabled when another sudo user can log in over SSH.
#   - Every sshd_config or jail change is validated, backed up and rolled back
#     when the service rejects it.
#
# OpsForge owns one block at the top of sshd_config. sshd uses the first value
# it reads for most keywords, so the block wins over the rest of the file and
# over drop-ins included later. Port lines add up instead, so other active
# Port lines in sshd_config are commented out while OpsForge manages the port.

SEC_SSHD_CONFIG="${SEC_SSHD_CONFIG:-/etc/ssh/sshd_config}"
SEC_SSHD_DROPIN_DIR="${SEC_SSHD_DROPIN_DIR:-/etc/ssh/sshd_config.d}"
SEC_F2B_JAIL="${SEC_F2B_JAIL:-/etc/fail2ban/jail.d/opsforge-sshd.local}"
SEC_OS_RELEASE="${SEC_OS_RELEASE:-/etc/os-release}"
SEC_LISTEN_WAIT="${SEC_LISTEN_WAIT:-5}"
SEC_BLOCK_BEGIN='# BEGIN OpsForge managed (Security menu)'
SEC_BLOCK_END='# END OpsForge managed'

# ---------------------------------------------------------------- helpers

sec_pager() { if [[ -t 1 ]] && command -v gum >/dev/null 2>&1; then gum pager; else cat; fi; }

# debian, rhel or unknown, from os-release ID and ID_LIKE.
sec_os_family() {
  local ids
  # shellcheck source=/dev/null
  ids="$(. "$SEC_OS_RELEASE" 2>/dev/null; printf '%s %s' "${ID:-}" "${ID_LIKE:-}")"
  case " $ids " in
    *' debian '*|*' ubuntu '*) echo debian;;
    *' rhel '*|*' fedora '*|*' centos '*|*' rocky '*|*' almalinux '*) echo rhel;;
    *) echo unknown;;
  esac
}

sec_pkg_install() {
  case "$(sec_os_family)" in
    debian)
      opsforge_run apt-update opsforge_sudo apt-get update -q &&
        opsforge_run apt-install opsforge_sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$@";;
    rhel)
      if command -v dnf >/dev/null 2>&1; then opsforge_run dnf-install opsforge_sudo dnf install -y -q "$@"
      else opsforge_run yum-install opsforge_sudo yum install -y -q "$@"; fi;;
    *) ui_error "Unsupported distribution. Install $* with your package manager."; return 1;;
  esac
}

sec_valid_port() { [[ "$1" =~ ^[0-9]{1,5}$ ]] && ((10#$1 >= 1 && 10#$1 <= 65535)); }

sec_valid_ip() { [[ "$1" =~ ^[0-9a-fA-F:.]+(/[0-9]{1,3})?$ && "$1" == *[.:]* ]]; }

sec_join() { local IFS="$1"; shift; printf '%s' "$*"; }

# Join stdin lines with commas, e.g. sec_ssh_ports | sec_csv.
sec_csv() { grep -v '^$' | paste -sd , -; }

# Split a space-separated string into the array named by $1 (OpsForge runs with IFS=$'\n\t').
sec_words() { local -n _out="$1"; IFS=' ' read -r -a _out <<< "${2:-}"; }

sec_has_systemd() { command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; }

# Write stdin to a root-owned file, keeping the mode and owner of an existing file.
sec_write_root_file() {
  local target="$1" tmp
  tmp="$(mktemp)"; cat > "$tmp"
  if [[ -e "$target" ]]; then opsforge_sudo tee -- "$target" >/dev/null < "$tmp"
  else opsforge_sudo install -D -m 644 -- "$tmp" "$target"; fi
  local rc=$?; rm -f -- "$tmp"; return "$rc"
}

sec_backup_root_file() {
  local target="$1" backup
  backup="$target.opsforge-$(date -u '+%Y%m%dT%H%M%S')"
  opsforge_sudo cp -p -- "$target" "$backup" || return
  printf '%s' "$backup"
}

# ---------------------------------------------------------------- SSH

sec_sshd_bin() {
  local c
  for c in "$(command -v sshd 2>/dev/null)" /usr/sbin/sshd /usr/bin/sshd; do
    [[ -n "$c" && -x "$c" ]] && { printf '%s' "$c"; return 0; }
  done
  return 1
}

# Effective server settings (`sshd -T`), lower-case keywords.
sec_sshd_effective() {
  local bin; bin="$(sec_sshd_bin)" || return 1
  opsforge_sudo "$bin" -T 2>/dev/null
}

sec_sshd_value() { sec_sshd_effective | awk -v k="$1" '$1==k {print $2; exit}'; }

# The ports sshd is configured to listen on, one per line.
sec_ssh_ports() {
  local ports
  ports="$(sec_sshd_effective | awk '$1=="port"{print $2}' | sort -un)"
  if [[ -z "$ports" ]]; then
    ports="$(opsforge_sudo cat "$SEC_SSHD_CONFIG" 2>/dev/null | awk 'tolower($1)=="port"{print $2}' | sort -un)"
  fi
  printf '%s\n' "${ports:-22}"
}

# The server port of the SSH connection OpsForge is running in, if any.
sec_session_port() {
  local -a f
  IFS=' ' read -r -a f <<< "${SSH_CONNECTION:-}"
  [[ "${#f[@]}" -ge 4 ]] && sec_valid_port "${f[3]}" && printf '%s\n' "${f[3]}"
  return 0
}

sec_session_client_ip() {
  local -a f
  IFS=' ' read -r -a f <<< "${SSH_CONNECTION:-}"
  [[ "${#f[@]}" -ge 1 ]] && sec_valid_ip "${f[0]}" && printf '%s\n' "${f[0]}"
  return 0
}

# Every port that must stay reachable: configured SSH ports plus this session's port.
sec_ssh_guard_ports() { { sec_ssh_ports; sec_session_port; } | grep -E '^[0-9]+$' | sort -un; }

# Render sshd_config (stdin) with the OpsForge block at the top.
# Usage: sec_sshd_render 'PORT[,PORT...]|' 'ROOTLOGIN|'   (empty = leave unmanaged
# unless the current block already manages it).
sec_sshd_render() {
  awk -v ports="$1" -v root="$2" -v begin="$SEC_BLOCK_BEGIN" -v end="$SEC_BLOCK_END" '
    { lines[NR] = $0 }
    END {
      inblock = 0
      for (i = 1; i <= NR; i++) {
        l = lines[i]
        if (l == begin) { inblock = 1; continue }
        if (inblock) {
          if (l == end) { inblock = 0; continue }
          split(l, w, /[ \t]+/)
          if (tolower(w[1]) == "port" && ports == "") oldports = oldports (oldports == "" ? "" : ",") w[2]
          if (tolower(w[1]) == "permitrootlogin" && root == "") root = w[2]
          continue
        }
        body[++n] = l
      }
      if (ports == "") ports = oldports
      print begin
      print "# Changed from the OpsForge Security menu. Edit there to keep the safety checks."
      np = split(ports, p, ",")
      for (j = 1; j <= np; j++) if (p[j] != "") print "Port " p[j]
      if (root != "") print "PermitRootLogin " root
      print end
      inmatch = 0
      for (i = 1; i <= n; i++) {
        l = body[i]
        split(l, w, /[ \t]+/)
        k = tolower(w[1] == "" ? w[2] : w[1])
        active = (l !~ /^[ \t]*#/)
        if (active && k == "match") inmatch = 1
        if (active && ports != "" && k == "port") { print "#opsforge# " l; continue }
        if (active && !inmatch && root != "" && k == "permitrootlogin") { print "#opsforge# " l; continue }
        print l
      }
    }'
}

# Refuse a port change in setups the OpsForge block can't control safely.
sec_ssh_port_preflight() {
  local f
  if opsforge_sudo cat "$SEC_SSHD_CONFIG" 2>/dev/null | grep -Eiq '^[[:space:]]*ListenAddress[[:space:]]+(\[[^]]*\]|[^[:space:]]*:[0-9]+$|[0-9.]+:[0-9]+)'; then
    ui_error "$SEC_SSHD_CONFIG sets a port on ListenAddress. Change the port there by hand."; return 1
  fi
  for f in "$SEC_SSHD_DROPIN_DIR"/*.conf; do
    [[ -e "$f" ]] || continue
    if opsforge_sudo grep -Eiq '^[[:space:]]*Port[[:space:]]' "$f" 2>/dev/null; then
      ui_error "$f also sets Port. Remove that line first, so OpsForge controls which ports sshd uses."; return 1
    fi
  done
}

sec_ssh_unit() {
  local u
  for u in ssh sshd; do systemctl is-active --quiet "$u.service" 2>/dev/null && { printf '%s' "$u"; return 0; }; done
  return 1
}

# Apply sshd changes without dropping existing sessions. Ubuntu 22.10+ starts
# sshd from ssh.socket, whose listening ports come from sshd_config through a
# generator, so a port change needs daemon-reload plus a socket restart.
sec_ssh_reload() {
  if sec_has_systemd; then
    if systemctl is-active --quiet ssh.socket 2>/dev/null; then
      opsforge_sudo systemctl daemon-reload && opsforge_sudo systemctl restart ssh.socket || return
      local u; if u="$(sec_ssh_unit)"; then opsforge_sudo systemctl reload "$u.service" || return; fi
      return 0
    fi
    local unit; unit="$(sec_ssh_unit)" || { ui_error 'Could not find a running ssh or sshd service.'; return 1; }
    opsforge_sudo systemctl reload "$unit.service"
  else
    opsforge_sudo service ssh reload 2>/dev/null || opsforge_sudo service sshd reload
  fi
}

# Validate a candidate sshd_config, install it, reload, and roll back on failure.
sec_sshd_apply() {
  local candidate="$1" bin backup
  bin="$(sec_sshd_bin)" || { ui_error 'sshd was not found.'; return 1; }
  if ! opsforge_sudo "$bin" -t -f "$candidate"; then
    ui_error 'sshd rejected the new configuration (sshd -t). Nothing was changed.'; return 1
  fi
  backup="$(sec_backup_root_file "$SEC_SSHD_CONFIG")" || { ui_error "Could not back up $SEC_SSHD_CONFIG."; return 1; }
  if ! sec_write_root_file "$SEC_SSHD_CONFIG" < "$candidate" || ! opsforge_sudo "$bin" -t || ! sec_ssh_reload; then
    ui_error "Applying the SSH change failed. Restoring $backup."
    if opsforge_sudo cp -p -- "$backup" "$SEC_SSHD_CONFIG"; then sec_ssh_reload || true; fi
    return 1
  fi
  ui_info "Backup of the previous config: $backup"
}

# Build a candidate from the live config and apply it. Args as sec_sshd_render.
sec_sshd_set() {
  local tmp rc=0
  tmp="$(mktemp)"
  opsforge_sudo cat "$SEC_SSHD_CONFIG" | sec_sshd_render "$1" "$2" > "$tmp" || { rm -f -- "$tmp"; return 1; }
  sec_sshd_apply "$tmp" || rc=$?
  rm -f -- "$tmp"
  return "$rc"
}

# Is anything listening on TCP port $1? Uses ss, or /proc/net/tcp* when ss is missing.
sec_port_listening() {
  if command -v ss >/dev/null 2>&1; then
    ss -ltnH 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]$1\$"
  else
    local hex; hex="$(printf '%04X' "$1")"
    cat /proc/net/tcp /proc/net/tcp6 2>/dev/null | awk -v p=":$hex" '$4=="0A" && substr($2, length($2)-4)==p {f=1} END {exit !f}'
  fi
}

sec_wait_listening() {
  local i
  for ((i = 0; i < SEC_LISTEN_WAIT; i++)); do sec_port_listening "$1" && return 0; sleep 1; done
  sec_port_listening "$1"
}

# SELinux only lets sshd bind ports labelled ssh_port_t.
sec_selinux_allow_ssh_port() {
  local port="$1"
  command -v selinuxenabled >/dev/null 2>&1 && selinuxenabled || return 0
  if ! command -v semanage >/dev/null 2>&1; then
    ui_info 'SELinux is on; installing semanage to label the new port.'
    sec_pkg_install policycoreutils-python-utils || true
    command -v semanage >/dev/null 2>&1 || { ui_error 'semanage is needed to allow sshd on a new port under SELinux.'; return 1; }
  fi
  opsforge_sudo semanage port -l 2>/dev/null | awk '$1=="ssh_port_t"' | grep -Eq "[ ,]$port(,|\$)" && return 0
  opsforge_sudo semanage port -a -t ssh_port_t -p tcp "$port" 2>/dev/null ||
    opsforge_sudo semanage port -m -t ssh_port_t -p tcp "$port" ||
    { ui_error "SELinux would not allow sshd on port $port."; return 1; }
}

# ---------------------------------------------------------------- firewall

# ufw, firewalld or none. UFW is preferred on Debian/Ubuntu, firewalld on RHEL.
sec_fw_backend() {
  if [[ -n "${SEC_FW_BACKEND:-}" ]]; then printf '%s' "$SEC_FW_BACKEND"; return; fi
  local fam; fam="$(sec_os_family)"
  if [[ "$fam" == rhel ]] && command -v firewall-cmd >/dev/null 2>&1; then echo firewalld
  elif command -v ufw >/dev/null 2>&1; then echo ufw
  elif command -v firewall-cmd >/dev/null 2>&1; then echo firewalld
  else echo none; fi
}

sec_fw_active() {
  case "$(sec_fw_backend)" in
    ufw) opsforge_sudo ufw status 2>/dev/null | grep -q '^Status: active';;
    firewalld) [[ "$(opsforge_sudo firewall-cmd --state 2>/dev/null)" == running ]];;
    *) return 1;;
  esac
}

# Port spec: PORT[-PORT]/tcp|udp. Prints the canonical form.
sec_fw_parse_spec() {
  local spec="$1" ports proto a b
  [[ "$spec" =~ ^([0-9]{1,5})(-([0-9]{1,5}))?/(tcp|udp)$ ]] || return 1
  a="${BASH_REMATCH[1]}"; b="${BASH_REMATCH[3]}"; proto="${BASH_REMATCH[4]}"
  sec_valid_port "$a" || return 1
  ports="$((10#$a))"
  if [[ -n "$b" ]]; then sec_valid_port "$b" && ((10#$b > 10#$a)) || return 1; ports+="-$((10#$b))"; fi
  printf '%s/%s' "$ports" "$proto"
}

sec_fw_spec_covers() {
  local spec="$1" port="$2" range lo hi
  [[ "$spec" == */tcp ]] || return 1
  range="${spec%/*}"; lo="${range%-*}"; hi="${range#*-}"
  ((port >= lo && port <= hi))
}

sec_fw_ufw_spec() { printf '%s' "${1/-/:}"; }

sec_fw_allow() {
  local spec="$1"
  case "$(sec_fw_backend)" in
    ufw) opsforge_run fw-allow opsforge_sudo ufw allow "$(sec_fw_ufw_spec "$spec")" comment 'OpsForge';;
    firewalld)
      if sec_fw_active; then
        opsforge_run fw-allow opsforge_sudo firewall-cmd --permanent --add-port="$spec" >/dev/null &&
          opsforge_sudo firewall-cmd --add-port="$spec" >/dev/null
      else
        opsforge_run fw-allow opsforge_sudo firewall-offline-cmd --add-port="$spec" >/dev/null
      fi;;
    *) ui_error 'No firewall is installed.'; return 1;;
  esac
}

# Remove an allow rule. Port 22 is also removed as the "ssh" service/app.
sec_fw_remove() {
  local spec="$1" ok=1
  case "$(sec_fw_backend)" in
    ufw)
      opsforge_sudo ufw delete allow "$(sec_fw_ufw_spec "$spec")" >/dev/null 2>&1 && ok=0
      if [[ "$spec" == 22/tcp ]]; then
        opsforge_sudo ufw delete allow 22 >/dev/null 2>&1 && ok=0
        opsforge_sudo ufw delete allow OpenSSH >/dev/null 2>&1 && ok=0
      fi;;
    firewalld)
      local -a pre=(firewall-cmd --permanent) run=(firewall-cmd)
      sec_fw_active || { pre=(firewall-offline-cmd); run=(); }
      opsforge_sudo "${pre[@]}" --remove-port="$spec" >/dev/null 2>&1 && ok=0
      ((${#run[@]})) && opsforge_sudo "${run[@]}" --remove-port="$spec" >/dev/null 2>&1
      if [[ "$spec" == 22/tcp ]]; then
        opsforge_sudo "${pre[@]}" --remove-service=ssh >/dev/null 2>&1 && ok=0
        ((${#run[@]})) && opsforge_sudo "${run[@]}" --remove-service=ssh >/dev/null 2>&1
      fi;;
  esac
  return "$ok"
}

sec_fw_deny() {
  local spec="$1"
  case "$(sec_fw_backend)" in
    ufw) opsforge_run fw-deny opsforge_sudo ufw deny "$(sec_fw_ufw_spec "$spec")" comment 'OpsForge';;
    # firewalld drops anything not allowed, so blocking is removing the allow rule.
    firewalld) sec_fw_remove "$spec" || ui_info "$spec was not open; firewalld already blocks it.";;
    *) ui_error 'No firewall is installed.'; return 1;;
  esac
}

# Refuse to touch a rule that covers a port SSH needs.
sec_fw_guard_spec() {
  local spec="$1" p
  while read -r p; do
    [[ -n "$p" ]] || continue
    if sec_fw_spec_covers "$spec" "$p"; then
      ui_error "$spec includes SSH port $p. OpsForge won't block it, so you can't lock yourself out."
      return 1
    fi
  done < <(sec_ssh_guard_ports)
}

# Allow every SSH port before the firewall is switched on.
sec_fw_allow_ssh() {
  local p ports=()
  mapfile -t ports < <(sec_ssh_guard_ports)
  ((${#ports[@]})) || { ui_error 'Could not tell which port SSH uses. Not enabling the firewall.'; return 1; }
  for p in "${ports[@]}"; do
    sec_fw_allow "$p/tcp" || { ui_error "Could not allow SSH port $p. Not enabling the firewall."; return 1; }
    ui_info "SSH port $p/tcp allowed."
  done
}

sec_fw_enable() {
  local backend; backend="$(sec_fw_backend)"
  [[ "$backend" != none ]] || { ui_error 'No firewall is installed. Use Install firewall first.'; return 1; }
  if sec_fw_active; then ui_info 'The firewall is already on.'; sec_fw_allow_ssh; return; fi
  ui_confirm "Turn on $backend? SSH port(s) $(sec_ssh_guard_ports | sec_csv) are allowed first." || return "$UI_BACK"
  sec_fw_allow_ssh || return 1
  case "$backend" in
    ufw) opsforge_run fw-enable opsforge_sudo ufw --force enable || return 1;;
    firewalld) opsforge_run fw-enable opsforge_sudo systemctl enable --now firewalld || return 1;;
  esac
  opsforge_audit "firewall-enable:$backend" success
  ui_success "$backend is on."
}

sec_fw_disable() {
  local backend; backend="$(sec_fw_backend)"
  sec_fw_active || { ui_info 'The firewall is already off.'; return 0; }
  ui_confirm "Turn off $backend? Every port will be reachable." || return "$UI_BACK"
  case "$backend" in
    ufw) opsforge_run fw-disable opsforge_sudo ufw disable || return 1;;
    firewalld) opsforge_run fw-disable opsforge_sudo systemctl disable --now firewalld || return 1;;
  esac
  opsforge_audit "firewall-disable:$backend" success
  ui_success "$backend is off."
}

sec_fw_status() {
  case "$(sec_fw_backend)" in
    ufw) opsforge_sudo ufw status verbose;;
    firewalld)
      printf 'firewalld: %s\n' "$(opsforge_sudo firewall-cmd --state 2>/dev/null || echo 'not running')"
      if sec_fw_active; then opsforge_sudo firewall-cmd --list-all
      else opsforge_sudo firewall-offline-cmd --list-all 2>/dev/null || true; fi;;
    *) echo 'No firewall installed (ufw or firewalld).';;
  esac
}

sec_fw_install() {
  local backend; backend="$(sec_fw_backend)"
  if [[ "$backend" != none ]]; then ui_info "$backend is already installed."; return 0; fi
  local pkg=ufw; [[ "$(sec_os_family)" == rhel ]] && pkg=firewalld
  ui_confirm "Install $pkg? It stays off until you choose Enable firewall." || return "$UI_BACK"
  sec_pkg_install "$pkg" || { ui_error "Could not install $pkg."; return 1; }
  if [[ "$pkg" == firewalld ]]; then
    # The package may be enabled for the next boot; allow SSH now so a reboot can't lock you out.
    SEC_FW_BACKEND=firewalld sec_fw_allow_ssh || true
  fi
  opsforge_audit "firewall-install:$pkg" success
  ui_success "$pkg installed. Use Enable firewall to turn it on."
}

# Ask for a port spec. Prints canonical spec(s), one per line (tcp+udp gives two).
sec_fw_ask_spec() {
  local port proto spec p
  port="$(ui_input 'Port or range (e.g. 443 or 6000-6010)' '')" || return
  proto="$(ui_choose 'Protocol' tcp udp 'tcp and udp')" || return
  for p in tcp udp; do
    [[ "$proto" == "$p" || "$proto" == 'tcp and udp' ]] || continue
    spec="$(sec_fw_parse_spec "$port/$p")" || { ui_error "Not a valid port or range: $port"; return 1; }
    printf '%s\n' "$spec"
  done
}

sec_fw_rule_action() {
  local action="$1" specs spec
  [[ "$(sec_fw_backend)" != none ]] || { ui_error 'No firewall is installed. Use Install firewall first.'; return 1; }
  specs="$(sec_fw_ask_spec)" || return
  for spec in $specs; do
    if [[ "$action" != allow ]]; then sec_fw_guard_spec "$spec" || return 1; fi
    case "$action" in
      allow) sec_fw_allow "$spec" && ui_success "Allowed $spec.";;
      deny) sec_fw_deny "$spec" && ui_success "Blocked $spec.";;
      remove) if sec_fw_remove "$spec"; then ui_success "Removed the rule for $spec."; else ui_info "No allow rule for $spec was found."; fi;;
    esac || return
    opsforge_audit "firewall-$action:$spec" success
  done
  sec_fw_active || ui_info 'The firewall is off; rules apply once it is enabled.'
}

sec_fw_menu() {
  while true; do
    local c; c="$(UI_MENU_INTRO="  $(ui_dim 'Backend:') $(sec_fw_backend)" ui_menu 'Firewall' 'Status and rules' 'Allow a port' 'Block a port' 'Remove a rule' \
      'Enable firewall' 'Disable firewall' 'Install firewall')" || return 0
    case "$c" in
      'Status and rules') ui_action "$c" sec_fw_status;;
      'Allow a port') ui_action "$c" sec_fw_rule_action allow;;
      'Block a port') ui_action "$c" sec_fw_rule_action deny;;
      'Remove a rule') ui_action "$c" sec_fw_rule_action remove;;
      'Enable firewall') ui_action "$c" sec_fw_enable;;
      'Disable firewall') ui_action "$c" sec_fw_disable;;
      'Install firewall') ui_action "$c" sec_fw_install;;
    esac
  done
}

# ---------------------------------------------------------------- Fail2Ban

sec_f2b_installed() { command -v fail2ban-client >/dev/null 2>&1; }

sec_f2b_running() { opsforge_sudo fail2ban-client ping >/dev/null 2>&1; }

sec_valid_duration() { [[ "$1" =~ ^(-1|[0-9]+[smhdw]?)$ ]]; }

# Read KEY from the OpsForge jail file.
sec_f2b_jail_get() {
  opsforge_sudo cat "$SEC_F2B_JAIL" 2>/dev/null | awk -F'[[:space:]]*=[[:space:]]*' -v k="$1" '$1==k {print $2; exit}'
}

# Usage: sec_f2b_render_jail PORTS MAXRETRY FINDTIME BANTIME IGNOREIP
sec_f2b_render_jail() {
  printf '# Managed by OpsForge (Security > Fail2Ban). Changes here may be replaced.\n'
  printf '[sshd]\nenabled = true\nport = %s\nmaxretry = %s\nfindtime = %s\nbantime = %s\n' "$1" "$2" "$3" "$4"
  local -a extra; sec_words extra "${5:-}"
  printf 'ignoreip = %s\n' "$(sec_join ' ' 127.0.0.1/8 ::1 "${extra[@]}")"
  # Distributions without a syslog file (Debian 12+, minimal images) log to the journal only.
  if [[ ! -e /var/log/auth.log && ! -e /var/log/secure ]]; then printf 'backend = systemd\n'; fi
}

# Write the jail, test the whole config, reload; restore the old file if rejected.
sec_f2b_apply_jail() {
  local tmp backup='' rc=0
  tmp="$(mktemp)"; cat > "$tmp"
  if opsforge_sudo test -e "$SEC_F2B_JAIL"; then backup="$(sec_backup_root_file "$SEC_F2B_JAIL")" || { rm -f -- "$tmp"; return 1; }; fi
  sec_write_root_file "$SEC_F2B_JAIL" < "$tmp" || rc=1
  rm -f -- "$tmp"
  if ((rc == 0)) && ! opsforge_sudo fail2ban-client -t >/dev/null 2>&1; then
    ui_error 'Fail2Ban rejected the jail configuration (fail2ban-client -t).'; rc=1
  fi
  if ((rc == 0)); then
    if sec_f2b_running; then opsforge_sudo fail2ban-client reload >/dev/null || rc=1
    elif sec_has_systemd; then opsforge_sudo systemctl enable --now fail2ban || rc=1
    fi
  fi
  if ((rc != 0)); then
    if [[ -n "$backup" ]]; then opsforge_sudo cp -p -- "$backup" "$SEC_F2B_JAIL"; else opsforge_sudo rm -f -- "$SEC_F2B_JAIL"; fi
    sec_f2b_running && opsforge_sudo fail2ban-client reload >/dev/null 2>&1
    ui_error 'The previous Fail2Ban configuration was restored.'
    return 1
  fi
  [[ -z "$backup" ]] || opsforge_sudo rm -f -- "$backup"
}

# The jail's own never-ban entries, without the loopback defaults.
sec_f2b_ignore_extra() { sec_f2b_jail_get ignoreip | tr ' ' '\n' | grep -vxE '127\.0\.0\.1/8|::1|' | paste -sd ' ' -; }

# Point the sshd jail at the given ports, keeping the other settings.
sec_f2b_set_ports() {
  sec_f2b_installed || return 0
  local maxretry findtime bantime
  maxretry="$(sec_f2b_jail_get maxretry)"; findtime="$(sec_f2b_jail_get findtime)"; bantime="$(sec_f2b_jail_get bantime)"
  sec_f2b_render_jail "$1" "${maxretry:-5}" "${findtime:-10m}" "${bantime:-1h}" "$(sec_f2b_ignore_extra)" |
    sec_f2b_apply_jail && ui_info "Fail2Ban now watches SSH on port(s) $1."
}

sec_f2b_configure() {
  sec_f2b_installed || { ui_error 'Fail2Ban is not installed. Use Install Fail2Ban first.'; return 1; }
  local maxretry findtime bantime ignore ip ports v
  v="$(sec_f2b_jail_get maxretry)"; maxretry="$(ui_input 'Failed logins before a ban' "${v:-5}")" || return
  [[ "$maxretry" =~ ^[1-9][0-9]{0,2}$ ]] || { ui_error 'Enter a number from 1 to 999.'; return 1; }
  v="$(sec_f2b_jail_get findtime)"; findtime="$(ui_input 'Counting window (e.g. 10m)' "${v:-10m}")" || return
  v="$(sec_f2b_jail_get bantime)"; bantime="$(ui_input 'Ban length (e.g. 1h, 1d, -1 = forever)' "${v:-1h}")" || return
  if ! sec_valid_duration "$findtime" || ! sec_valid_duration "$bantime"; then ui_error 'Use a number with s, m, h, d or w (or -1 for a permanent ban).'; return 1; fi
  ignore="$(sec_f2b_ignore_extra)"
  ip="$(sec_session_client_ip)"
  if [[ -n "$ip" && " $ignore " != *" $ip "* ]]; then ignore="${ignore:+$ignore }$ip"; fi
  ignore="$(ui_input 'Never ban these IPs/CIDRs (space separated; your IP is suggested)' "$ignore")" || return
  local -a ips; sec_words ips "$ignore"
  for ip in "${ips[@]}"; do sec_valid_ip "$ip" || { ui_error "Not an IP or CIDR: $ip"; return 1; }; done
  ports="$(sec_ssh_ports | sec_csv)"
  sec_f2b_render_jail "$ports" "$maxretry" "$findtime" "$bantime" "${ips[*]}" | sec_f2b_apply_jail || return 1
  opsforge_audit f2b-configure-sshd success
  ui_success "SSH protection saved: ban for $bantime after $maxretry failures within $findtime (port $ports)."
}

sec_f2b_install() {
  if sec_f2b_installed; then ui_info "Fail2Ban is already installed: $(fail2ban-client --version 2>/dev/null | head -1)"; return 0; fi
  ui_confirm 'Install Fail2Ban and protect SSH with it?' || return "$UI_BACK"
  if [[ "$(sec_os_family)" == rhel ]] && ! rpm -q epel-release >/dev/null 2>&1; then
    ui_info 'Fail2Ban comes from EPEL on RHEL-family systems; enabling it.'
    sec_pkg_install epel-release || ui_info 'Could not install epel-release; trying Fail2Ban anyway.'
  fi
  local pkgs=(fail2ban); [[ "$(sec_os_family)" == rhel ]] && command -v firewall-cmd >/dev/null 2>&1 && pkgs+=(fail2ban-firewalld)
  sec_pkg_install "${pkgs[@]}" || { ui_error 'Could not install Fail2Ban.'; return 1; }
  local ip; ip="$(sec_session_client_ip)"
  sec_f2b_render_jail "$(sec_ssh_ports | sec_csv)" 5 10m 1h "$ip" | sec_f2b_apply_jail || return 1
  opsforge_audit f2b-install success
  ui_success 'Fail2Ban is installed and protecting SSH (5 failures in 10m = 1h ban).'
  [[ -z "$ip" ]] || ui_info "Your current IP $ip is on the never-ban list."
}

sec_f2b_jails() {
  opsforge_sudo fail2ban-client status 2>/dev/null | sed -n 's/.*Jail list:[[:space:]]*//p' | tr ',' '\n' | opsforge_trim | grep -v '^$'
}

sec_f2b_banned() {
  opsforge_sudo fail2ban-client status "$1" 2>/dev/null | sed -n 's/.*Banned IP list:[[:space:]]*//p' | tr ' ' '\n' | grep -v '^$'
}

sec_f2b_status() {
  sec_f2b_installed || { echo 'Fail2Ban: not installed'; return 0; }
  if sec_has_systemd; then printf 'Service: %s (boot: %s)\n' "$(systemctl is-active fail2ban 2>/dev/null || true)" "$(systemctl is-enabled fail2ban 2>/dev/null || true)"; fi
  sec_f2b_running || { echo 'Fail2Ban is not running.'; return 0; }
  local j
  while read -r j; do
    printf '\n'; opsforge_sudo fail2ban-client status "$j"
  done < <(sec_f2b_jails)
  if opsforge_sudo test -e "$SEC_F2B_JAIL"; then printf '\nOpsForge SSH jail (%s):\n' "$SEC_F2B_JAIL"; opsforge_sudo cat "$SEC_F2B_JAIL"; fi
}

sec_f2b_banned_list() {
  sec_f2b_running || { ui_info 'Fail2Ban is not running.'; return 0; }
  local j ip n=0
  while read -r j; do
    while read -r ip; do [[ -n "$ip" ]] && printf '%-16s %s\n' "$j" "$ip" && n=$((n + 1)); done < <(sec_f2b_banned "$j")
  done < <(sec_f2b_jails)
  ((n)) || ui_info 'No IPs are banned right now.'
}

sec_f2b_unban() {
  sec_f2b_running || { ui_info 'Fail2Ban is not running.'; return 0; }
  local -a items=(); local j ip pick
  while read -r j; do
    while read -r ip; do [[ -n "$ip" ]] && items+=("$ip  ($j)"); done < <(sec_f2b_banned "$j")
  done < <(sec_f2b_jails)
  if ((${#items[@]} == 0)); then
    ip="$(ui_input 'No bans listed. IP to unban anyway' '')" || return
    sec_valid_ip "$ip" || { ui_error "Not an IP address: $ip"; return 1; }
    opsforge_sudo fail2ban-client unban "$ip" >/dev/null && ui_success "Unbanned $ip."; return
  fi
  pick="$(ui_choose 'IP to unban' "${items[@]}")" || return
  ip="${pick%%  (*}"; j="${pick##*(}"; j="${j%)}"
  sec_valid_ip "$ip" || { ui_error "Not an IP address: $ip"; return 1; }
  opsforge_run f2b-unban opsforge_sudo fail2ban-client set "$j" unbanip "$ip" >/dev/null || { ui_error "Could not unban $ip."; return 1; }
  opsforge_audit "f2b-unban:$j:$ip" success
  ui_success "Unbanned $ip from $j."
}

sec_f2b_service() {
  sec_f2b_installed || { ui_error 'Fail2Ban is not installed.'; return 1; }
  case "$1" in
    restart) opsforge_sudo systemctl enable fail2ban >/dev/null 2>&1; opsforge_run f2b-restart opsforge_sudo systemctl restart fail2ban && ui_success 'Fail2Ban restarted.';;
    stop) ui_confirm 'Stop Fail2Ban? SSH will not be protected from brute force until it starts again.' || return "$UI_BACK"
      opsforge_run f2b-stop opsforge_sudo systemctl stop fail2ban && ui_success 'Fail2Ban stopped.';;
  esac
}

sec_f2b_menu() {
  while true; do
    local c; c="$(ui_menu 'Fail2Ban' 'Status and jails' 'Banned IPs' 'Unban an IP' 'Configure SSH protection' \
      'Install Fail2Ban' 'Start / restart' 'Stop')" || return 0
    case "$c" in
      'Status and jails') ui_action "$c" sec_f2b_status;;
      'Banned IPs') ui_action "$c" sec_f2b_banned_list;;
      'Unban an IP') ui_action "$c" sec_f2b_unban;;
      'Configure SSH protection') ui_action "$c" sec_f2b_configure;;
      'Install Fail2Ban') ui_action "$c" sec_f2b_install;;
      'Start / restart') ui_action "$c" sec_f2b_service restart;;
      Stop) ui_action "$c" sec_f2b_service stop;;
    esac
  done
}

# ---------------------------------------------------------------- SSH port

sec_ssh_pending_file() { printf '%s/state/ssh-port-change' "$OPFORGE_DATA_DIR"; }

# Make NEW reachable everywhere, then have sshd listen on old ports plus NEW.
sec_ssh_port_stage() {
  local new="$1"; shift
  local -a old=("$@")
  sec_selinux_allow_ssh_port "$new" || return 1
  if [[ "$(sec_fw_backend)" != none ]]; then
    sec_fw_allow "$new/tcp" || { ui_error "Could not open $new/tcp in the firewall. Nothing else was changed."; return 1; }
    ui_info "Firewall: $new/tcp allowed."
  fi
  sec_f2b_set_ports "$(sec_join , "${old[@]}" "$new")" || ui_info 'Fail2Ban was not updated; check it from the Fail2Ban menu.'
  sec_sshd_set "$(sec_join , "${old[@]}" "$new")" '' || return 1
  if ! sec_wait_listening "$new"; then
    ui_error "sshd is not listening on $new. Going back to the previous ports."
    sec_ssh_port_finish revert "$new" "${old[@]}"
    return 1
  fi
  printf 'new=%s\nold=%s\n' "$new" "$(sec_join , "${old[@]}")" | opsforge_atomic_write "$(sec_ssh_pending_file)"
}

# keep: listen on NEW only and close the old ports. revert: go back to the old ports.
sec_ssh_port_finish() {
  local mode="$1" new="$2"; shift 2
  local -a old=("$@") close=()
  local p
  if [[ "$mode" == keep ]]; then
    sec_sshd_set "$new" '' || return 1
    if ! sec_wait_listening "$new"; then
      ui_error "sshd stopped listening on $new. Keeping $(sec_join , "${old[@]}") open as well."
      sec_sshd_set "$(sec_join , "${old[@]}" "$new")" '' || true
      return 1
    fi
    sec_f2b_set_ports "$new" || true
    close=("${old[@]}")
  else
    sec_sshd_set "$(sec_join , "${old[@]}")" '' || return 1
    sec_f2b_set_ports "$(sec_join , "${old[@]}")" || true
    close=("$new")
  fi
  if [[ "$(sec_fw_backend)" != none ]]; then
    for p in "${close[@]}"; do sec_fw_remove "$p/tcp" && ui_info "Firewall: closed $p/tcp."; done
  fi
  rm -f -- "$(sec_ssh_pending_file)"
  opsforge_audit "ssh-port-$mode:$new" success
  if [[ "$mode" == keep ]]; then ui_success "SSH now listens only on port $new."
  else ui_success "SSH is back on port(s) $(sec_join , "${old[@]}")."; fi
}

sec_ssh_port_decide() {
  local new="$1"; shift
  local choice
  choice="$(ui_choose "Did a new SSH connection on port $new work?" \
    "Yes: keep $new and close $(sec_join , "$@")" \
    "No: go back to $(sec_join , "$@")" \
    'Decide later (both stay open)')" || choice='Decide later'
  case "$choice" in
    Yes*) sec_ssh_port_finish keep "$new" "$@";;
    No*) sec_ssh_port_finish revert "$new" "$@";;
    *) ui_info 'Both ports stay open. Come back to Security > SSH port to finish.';;
  esac
}

sec_ssh_port_change() {
  local f; f="$(sec_ssh_pending_file)"
  if [[ -f "$f" ]]; then
    local pnew pold; local -a polds
    pnew="$(sed -n 's/^new=//p' "$f")"; pold="$(sed -n 's/^old=//p' "$f")"
    ui_info "A change to port $pnew is waiting for confirmation (old: $pold)."
    IFS=',' read -r -a polds <<< "$pold"
    sec_ssh_port_decide "$pnew" "${polds[@]}"; return
  fi
  sec_sshd_bin >/dev/null || { ui_error 'OpenSSH server (sshd) was not found.'; return 1; }
  sec_ssh_port_preflight || return 1
  local -a old; mapfile -t old < <(sec_ssh_ports)
  printf 'SSH listens on: %s\n' "$(sec_join , "${old[@]}")"
  local port; port="$(ui_input 'New SSH port (1024-65535 recommended)' '')" || return
  sec_valid_port "$port" || { ui_error "Not a valid port: $port"; return 1; }
  port="$((10#$port))"
  if printf '%s\n' "${old[@]}" | grep -qx "$port"; then ui_info "SSH already listens on $port."; return 0; fi
  if sec_port_listening "$port"; then ui_error "Port $port is already used by another service."; return 1; fi
  ui_confirm "Add port $port to SSH? $(sec_join , "${old[@]}") stays open until you confirm $port works." || return "$UI_BACK"
  sec_ssh_port_stage "$port" "${old[@]}" || return 1
  local user="${SUDO_USER:-${USER:-root}}" host; host="$(hostname -f 2>/dev/null || hostname)"
  ui_success "SSH now listens on $(sec_join , "${old[@]}") and $port."
  printf '\nKeep this session open. In a NEW terminal, run:\n\n    ssh -p %s %s@%s\n\n' "$port" "$user" "$host"
  sec_ssh_port_decide "$port" "${old[@]}"
}

# ---------------------------------------------------------------- root login

sec_login_users() {
  local min; min="$(awk '$1=="UID_MIN"{print $2}' /etc/login.defs 2>/dev/null)"
  getent passwd | awk -F: -v min="${min:-1000}" '$3 >= min && $3 != 65534 && $7 !~ /(nologin|false)$/ {print $1 ":" $6}'
}

sec_user_is_sudoer() {
  id -nG "$1" 2>/dev/null | tr ' ' '\n' | grep -Eqx 'sudo|wheel|admin' && return 0
  opsforge_sudo sudo -l -U "$1" 2>/dev/null | grep -Eq '\(ALL( : ALL)?\)'
}

# How USER (with HOME) can log in over SSH: key, password, or nothing (fails).
sec_user_ssh_method() {
  local user="$1" home="$2" deny allowu allowg
  deny="$(sec_sshd_value denyusers)"; allowu="$(sec_sshd_value allowusers)"; allowg="$(sec_sshd_value allowgroups)"
  if [[ -n "$deny" ]] && sec_sshd_effective | awk '$1=="denyusers"{print $2}' | grep -qx "$user"; then return 1; fi
  if [[ -n "$allowu" ]] && ! sec_sshd_effective | awk '$1=="allowusers"{print $2}' | sed 's/@.*//' | grep -qx "$user"; then return 1; fi
  if [[ -n "$allowg" ]] && ! id -nG "$user" 2>/dev/null | tr ' ' '\n' | grep -qxF -f <(sec_sshd_effective | awk '$1=="allowgroups"{print $2}'); then return 1; fi
  if opsforge_sudo grep -Eqs '(ssh-(rsa|ed25519|dss)|ecdsa-sha2-|sk-(ssh|ecdsa))' "$home/.ssh/authorized_keys"; then echo key; return 0; fi
  if [[ "$(sec_sshd_value passwordauthentication)" == yes ]]; then
    local hash; hash="$(opsforge_sudo getent shadow "$user" 2>/dev/null | cut -d: -f2)"
    [[ -n "$hash" && "${hash:0:1}" != '!' && "${hash:0:1}" != '*' ]] && { echo password; return 0; }
  fi
  return 1
}

# Lines "user (key)" / "user (password)" for sudo users who can log in over SSH.
sec_admin_candidates() {
  local line user home method
  while IFS= read -r line; do
    user="${line%%:*}"; home="${line#*:}"
    [[ "$user" != root ]] || continue
    sec_user_is_sudoer "$user" || continue
    method="$(sec_user_ssh_method "$user" "$home")" || continue
    printf '%s (%s)\n' "$user" "$method"
  done < <(sec_login_users)
}

# Gate for any change that stops root logging in with what it uses now.
sec_root_login_gate() {
  local -a cands; local pick
  mapfile -t cands < <(sec_admin_candidates)
  if ((${#cands[@]} == 0)); then
    ui_error 'No other account can log in over SSH and use sudo, so turning off root login would lock you out.'
    printf '%s\n' 'Create one first, for example:' '    adduser deploy && usermod -aG sudo deploy   (wheel on RHEL)' \
      '    then copy your SSH key into /home/deploy/.ssh/authorized_keys'
    return 1
  fi
  pick="$(ui_choose 'Which account will you log in with instead of root?' "${cands[@]}")" || return
  ui_confirm "Have you logged in as ${pick%% *} over SSH in another session and run sudo successfully?" ||
    { ui_info "Test that first, then come back. Root login was not changed."; return "$UI_BACK"; }
}

sec_root_login() {
  sec_sshd_bin >/dev/null || { ui_error 'OpenSSH server (sshd) was not found.'; return 1; }
  local current mode choice
  current="$(sec_sshd_value permitrootlogin)"
  printf 'Root login over SSH is now: %s\n' "${current:-unknown}"
  choice="$(ui_choose 'Root login over SSH' 'Disable root login' 'Allow root with SSH keys only' 'Allow root with keys or password')" || return
  case "$choice" in
    Disable*) mode=no;;
    *'keys only') mode=prohibit-password;;
    *) mode=yes;;
  esac
  [[ "$mode" != "$current" ]] || { ui_info "Root login is already $mode."; return 0; }
  if [[ "$mode" == no ]] || { [[ "$mode" == prohibit-password ]] && [[ "$(sec_user_ssh_method root /root 2>/dev/null)" != key ]]; }; then
    if [[ "$mode" == prohibit-password ]]; then ui_info 'root has no SSH key, so this also stops root logging in.'; fi
    sec_root_login_gate || return
  elif [[ "$mode" == yes ]]; then
    ui_confirm 'Allow root to log in with a password? This is the setting bots try to brute-force.' || return "$UI_BACK"
  fi
  sec_sshd_set '' "$mode" || return 1
  current="$(sec_sshd_value permitrootlogin)"
  opsforge_audit "ssh-permitrootlogin:$mode" success
  ui_success "PermitRootLogin is now ${current:-$mode}. Open sessions stay connected."
}

# ---------------------------------------------------------------- overview

sec_overview() {
  printf 'SSH\n'
  if sec_sshd_bin >/dev/null; then
    printf '  Ports: %s\n  Root login: %s\n  Password login: %s\n' "$(sec_ssh_ports | sec_csv)" \
      "$(sec_sshd_value permitrootlogin || true)" "$(sec_sshd_value passwordauthentication || true)"
    [[ ! -f "$(sec_ssh_pending_file)" ]] || printf '  Port change waiting for confirmation (Security > SSH port)\n'
  else
    printf '  sshd not found\n'
  fi
  local backend; backend="$(sec_fw_backend)"
  printf '\nFirewall\n  %s: ' "$backend"
  if [[ "$backend" == none ]]; then echo 'not installed'; elif sec_fw_active; then echo on; else echo off; fi
  printf '\nFail2Ban\n  '
  if ! sec_f2b_installed; then echo 'not installed'
  elif sec_f2b_running; then
    local n=0 j; while read -r j; do n=$((n + $(sec_f2b_banned "$j" | grep -c .))); done < <(sec_f2b_jails)
    printf 'running, jails: %s, banned IPs: %s\n' "$(sec_f2b_jails | sec_csv)" "$n"
  else echo 'installed, not running'; fi
}

security_menu() {
  while true; do
    local c; c="$(ui_menu 'Security' 'Overview' 'Firewall' 'Fail2Ban' 'SSH port' 'Root login')" || return 0
    case "$c" in
      Overview) ui_action 'Security overview' sec_overview;;
      Firewall) ui_open 'Firewall' sec_fw_menu;;
      Fail2Ban) ui_open 'Fail2Ban' sec_f2b_menu;;
      'SSH port') ui_action 'SSH port' sec_ssh_port_change;;
      'Root login') ui_action 'Root login' sec_root_login;;
    esac
  done
}
