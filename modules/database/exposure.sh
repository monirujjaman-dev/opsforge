#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2153  # DBS_* state is shared by modules/database/*.sh
# Is the selected database server reachable from other machines, and switch it
# between local-only and remote access. Uses the Security menu's firewall code.
#
# Safety rules:
#   - The server's config is backed up before a change; after the restart
#     OpsForge checks that it answers and listens where intended, and restores
#     the backup (and restarts again) when it does not.
#   - Remote access asks who may connect and recommends one IP or subnet. The
#     firewall rule is added before the server starts listening publicly.
#   - Going local-only first shows which remote clients are connected now.
#   - Firewall rules for an SSH port are never removed.
#   - MongoDB is never opened while authorization is disabled.
#   - Containers are reported, not changed: Docker publishes ports with its own
#     iptables rules ahead of UFW/firewalld, so the fix is the -p mapping.

DBS_ETC="${DBS_ETC:-/etc}"
DBS_MONGOD_CONF="${DBS_MONGOD_CONF:-$DBS_ETC/mongod.conf}"
DBS_MSSQL_CONF_BIN="${DBS_MSSQL_CONF_BIN:-/opt/mssql/bin/mssql-conf}"
DBS_HBA_TAG='# opsforge-remote'

# ---------------------------------------------------------------- state

# Firewall sources allowed to reach TCP port $1, one per line ("Anywhere" or an address).
dbs_fw_port_sources() {
  local port="$1"
  case "$(sec_fw_backend)" in
    ufw)
      local line to from re='^([^ ]+)( \(v6\))?[[:space:]]+ALLOW( IN)?[[:space:]]+(.+)$'
      while IFS= read -r line; do
        line="${line%%#*}"; line="${line%"${line##*[![:space:]]}"}"
        [[ "$line" =~ $re ]] || continue
        to="${BASH_REMATCH[1]}"; from="${BASH_REMATCH[4]}"; from="${from% (v6)}"
        dbs_ufw_to_covers "$to" "$port" && printf '%s\n' "$from"
      done < <(opsforge_sudo ufw status 2>/dev/null)
      ;;
    firewalld)
      local p svc rule
      for p in $(opsforge_sudo firewall-cmd --list-ports 2>/dev/null | tr ' ' '\n'); do
        [[ "$p" == */tcp ]] && sec_fw_spec_covers "$p" "$port" && echo Anywhere
      done
      for svc in $(opsforge_sudo firewall-cmd --list-services 2>/dev/null | tr ' ' '\n'); do
        [[ "$(dbs_fw_service_port "$svc")" == "$port" ]] && echo Anywhere
      done
      while IFS= read -r rule; do
        [[ "$rule" == *accept* ]] || continue
        [[ "$rule" == *"port=\"$port\""* || ( -n "$(dbs_fw_service_for_port "$port")" && "$rule" == *"service name=\"$(dbs_fw_service_for_port "$port")\""* ) ]] || continue
        if [[ "$rule" =~ source\ address=\"([^\"]+)\" ]]; then printf '%s\n' "${BASH_REMATCH[1]}"; else echo Anywhere; fi
      done < <(opsforge_sudo firewall-cmd --list-rich-rules 2>/dev/null)
      ;;
  esac | sort -u
}

# Does a UFW "To" column (5432, 5432/tcp, 5000:6000/tcp, Anywhere) include TCP port $2?
dbs_ufw_to_covers() {
  local to="$1" port="$2" range lo hi
  [[ "$to" == Anywhere ]] && return 0
  [[ "$to" == */udp ]] && return 1
  range="${to%/tcp}"
  [[ "$range" =~ ^[0-9]+(:[0-9]+)?$ ]] || return 1
  lo="${range%:*}"; hi="${range#*:}"
  ((port >= lo && port <= hi))
}

dbs_fw_service_port() { case "$1" in postgresql) echo 5432;; mysql) echo 3306;; mongodb) echo 27017;; mssql) echo 1433;; esac; }
dbs_fw_service_for_port() { case "$1" in 5432) echo postgresql;; 3306) echo mysql;; 27017) echo mongodb;; 1433) echo mssql;; esac; }

dbs_binds_public() {
  local b; local -a list
  IFS=',' read -r -a list <<<"$DBS_BINDS"
  for b in "${list[@]}"; do [[ -n "$b" ]] && ! dbs_is_loopback "$b" && return 0; done
  return 1
}

# Sets DBS_EXPO (local, public, restricted, blocked, unpublished, stopped) and DBS_EXPO_TEXT.
dbs_exposure() {
  DBS_EXPO='' DBS_EXPO_TEXT=''
  if [[ "$DBS_KIND" == docker ]]; then
    if [[ "$DBS_BINDS" == host ]]; then dbs_exposure_native; DBS_EXPO_TEXT+=' (container uses the host network)'; return; fi
    if [[ -z "$DBS_PORT" ]]; then DBS_EXPO=unpublished; DBS_EXPO_TEXT='not published: only containers on its Docker network can connect'; return; fi
    if dbs_binds_public; then DBS_EXPO=public; DBS_EXPO_TEXT="PUBLIC: published on ${DBS_BINDS} port $DBS_PORT (Docker bypasses UFW/firewalld)"
    else DBS_EXPO=local; DBS_EXPO_TEXT="local only: published on ${DBS_BINDS} port $DBS_PORT"; fi
    return
  fi
  dbs_exposure_native
}

dbs_exposure_native() {
  if [[ "$DBS_STATE" != running || -z "$DBS_BINDS" ]]; then DBS_EXPO=stopped; DBS_EXPO_TEXT='not running'; return; fi
  if ! dbs_binds_public; then DBS_EXPO=local; DBS_EXPO_TEXT="local only: listens on ${DBS_BINDS}"; return; fi
  local backend; backend="$(sec_fw_backend)"
  if [[ "$backend" == none ]] || ! sec_fw_active; then
    DBS_EXPO=public; DBS_EXPO_TEXT="PUBLIC: listens on ${DBS_BINDS} and no firewall is on"; return
  fi
  local sources; sources="$(dbs_fw_port_sources "$DBS_PORT" | paste -sd , -)"
  if [[ -z "$sources" ]]; then DBS_EXPO=blocked; DBS_EXPO_TEXT="listens on ${DBS_BINDS}, but the $backend firewall blocks port $DBS_PORT"
  elif [[ ",$sources," == *,Anywhere,* ]]; then DBS_EXPO=public; DBS_EXPO_TEXT="PUBLIC: listens on ${DBS_BINDS} and $backend allows port $DBS_PORT from anywhere"
  else DBS_EXPO=restricted; DBS_EXPO_TEXT="restricted: listens on ${DBS_BINDS}; $backend allows port $DBS_PORT only from $sources"; fi
}

# Re-read where the native server listens.
dbs_refresh_binds() {
  local line
  line="$(dbs_detect_native | awk -F '|' -v t="$DBS_TARGET" '$3 == t' | head -n 1)"
  if [[ -n "$line" ]]; then dbs_select "$line"; else DBS_BINDS=''; DBS_STATE=stopped; fi
}

# ---------------------------------------------------------------- firewall

dbs_fw_open() {
  local port="$1" src="${2:-}"
  if [[ -z "$src" ]]; then sec_fw_allow "$port/tcp"; return; fi
  case "$(sec_fw_backend)" in
    ufw) opsforge_run fw-allow opsforge_sudo ufw allow from "$src" to any port "$port" proto tcp comment 'OpsForge database';;
    firewalld)
      local fam=ipv4; [[ "$src" == *:* ]] && fam=ipv6
      local rule="rule family=\"$fam\" source address=\"$src\" port port=\"$port\" protocol=\"tcp\" accept"
      if sec_fw_active; then
        opsforge_run fw-allow opsforge_sudo firewall-cmd --permanent --add-rich-rule="$rule" >/dev/null &&
          opsforge_sudo firewall-cmd --add-rich-rule="$rule" >/dev/null
      else opsforge_run fw-allow opsforge_sudo firewall-offline-cmd --add-rich-rule="$rule" >/dev/null; fi;;
    *) return 1;;
  esac
}

# Remove every allow rule for TCP port $1 (never for an SSH port).
dbs_fw_close() {
  local port="$1"
  sec_fw_guard_spec "$port/tcp" || return 1
  case "$(sec_fw_backend)" in
    ufw)
      local nums=() n line re='^\[ *([0-9]+)\] ([^ ]+)( \(v6\))?[[:space:]]+ALLOW'
      while IFS= read -r line; do
        [[ "$line" =~ $re ]] || continue
        local num="${BASH_REMATCH[1]}" to="${BASH_REMATCH[2]}"
        [[ "$to" != Anywhere ]] && dbs_ufw_to_covers "$to" "$port" && nums+=("$num")
      done < <(opsforge_sudo ufw status numbered 2>/dev/null)
      # Delete from the highest number so the others keep their numbers.
      for n in $(printf '%s\n' "${nums[@]}" | sort -rn); do
        opsforge_run fw-delete opsforge_sudo ufw --force delete "$n" >/dev/null || return 1
      done;;
    firewalld)
      sec_fw_remove "$port/tcp" || true
      local svc rule; svc="$(dbs_fw_service_for_port "$port")"
      local -a pre=(firewall-cmd --permanent) run=(firewall-cmd)
      sec_fw_active || { pre=(firewall-offline-cmd); run=(); }
      if [[ -n "$svc" ]]; then
        opsforge_sudo "${pre[@]}" --remove-service="$svc" >/dev/null 2>&1 || true
        ((${#run[@]} == 0)) || opsforge_sudo "${run[@]}" --remove-service="$svc" >/dev/null 2>&1 || true
      fi
      while IFS= read -r rule; do
        [[ "$rule" == *"port=\"$port\""* || ( -n "$svc" && "$rule" == *"service name=\"$svc\""* ) ]] || continue
        opsforge_sudo "${pre[@]}" --remove-rich-rule="$rule" >/dev/null 2>&1 || true
        ((${#run[@]} == 0)) || opsforge_sudo "${run[@]}" --remove-rich-rule="$rule" >/dev/null 2>&1 || true
      done < <(opsforge_sudo firewall-cmd --list-rich-rules 2>/dev/null)
      ;;
  esac
}

# ---------------------------------------------------------------- config files

dbs_backup_file() { [[ ! -e "$1" ]] || opsforge_sudo cp -p -- "$1" "$1.opsforge-bak"; }
dbs_restore_file() {
  if [[ -e "$1.opsforge-bak" ]]; then opsforge_sudo cp -p -- "$1.opsforge-bak" "$1"
  else opsforge_sudo rm -f -- "$1"; fi
}
dbs_discard_backup() { opsforge_sudo rm -f -- "$1.opsforge-bak"; }

# OpsForge's own MySQL/MariaDB option file, read after the distribution's.
dbs_mycnf_file() {
  local d
  for d in "$DBS_ETC/mysql/mariadb.conf.d" "$DBS_ETC/mysql/mysql.conf.d" "$DBS_ETC/my.cnf.d" "$DBS_ETC/mysql/conf.d"; do
    [[ -d "$d" ]] && { printf '%s/zz-opsforge.cnf' "$d"; return 0; }
  done
  return 1
}

# Set KEY = VALUE under [mysqld] in OpsForge's option file.
dbs_mycnf_set() {
  local key="$1" value="$2" f current
  f="$(dbs_mycnf_file)" || { ui_error "No MySQL/MariaDB config directory found under $DBS_ETC."; return 1; }
  current="$(opsforge_sudo cat -- "$f" 2>/dev/null || true)"
  { printf '# Managed by OpsForge (Databases menu).\n[mysqld]\n'
    printf '%s\n' "$current" | awk -v k="$key" '
      /^#/ || /^\[mysqld\]/ || NF == 0 {next}
      { split($0, kv, "="); name = kv[1]; gsub(/[[:space:]]/, "", name); gsub(/_/, "-", name)
        key = k; gsub(/_/, "-", key); if (name != key) print }'
    printf '%s = %s\n' "$key" "$value"
  } | sec_write_root_file "$f"
}

dbs_hba_method() {
  local enc; enc="$(dbs_q 'SHOW password_encryption;' 2>/dev/null)"
  [[ "$enc" == scram-sha-256 ]] && echo scram-sha-256 || echo md5
}

dbs_cidr() {
  local src="$1"
  [[ "$src" == */* ]] && { printf '%s' "$src"; return; }
  [[ "$src" == *:* ]] && printf '%s/128' "$src" || printf '%s/32' "$src"
}

# Write the pg_hba.conf lines OpsForge manages (none for local-only).
dbs_pg_hba_write() {
  local hba="$1" src="$2" mode="$3" method content
  content="$(opsforge_sudo cat -- "$hba" | grep -vF -- "$DBS_HBA_TAG")"
  if [[ "$mode" == public ]]; then
    method="$(dbs_hba_method)"
    if [[ -z "$src" ]]; then
      content+=$'\n'"host all all 0.0.0.0/0 $method $DBS_HBA_TAG"$'\n'"host all all ::/0 $method $DBS_HBA_TAG"
    else
      content+=$'\n'"host all all $(dbs_cidr "$src") $method $DBS_HBA_TAG"
    fi
  fi
  printf '%s\n' "$content" | sec_write_root_file "$hba"
}

# Wait until the restarted server answers and listens as intended.
dbs_verify_bind() {
  local mode="$1" i
  for ((i = 0; i <= DBS_WAIT; i++)); do
    if dbs_probe >/dev/null 2>&1; then
      dbs_refresh_binds
      if [[ "$mode" == public ]] && dbs_binds_public; then return 0; fi
      if [[ "$mode" == local && -n "$DBS_BINDS" ]] && ! dbs_binds_public; then return 0; fi
    fi
    ((i < DBS_WAIT)) && sleep 1
  done
  return 1
}

dbs_restart_service() {
  [[ "$DBS_TARGET" == *.service ]] || { ui_error "$DBS_TARGET is not a systemd service, so OpsForge can't restart it."; return 1; }
  opsforge_run dbserver-restart opsforge_sudo systemctl restart -- "$DBS_TARGET"
}

# Change where a native server listens: local (loopback) or public (all
# interfaces). Backs up, restarts, verifies and rolls back on failure.
dbs_bind_apply() {
  local mode="$1" src="${2:-}" files=() f
  case "$DBS_ENGINE" in
    postgresql)
      local datadir hba
      if ! datadir="$(dbs_q 'SHOW data_directory;')" || ! hba="$(dbs_q 'SHOW hba_file;')"; then
        ui_error 'Could not read the PostgreSQL file locations.'; return 1
      fi
      files=("$datadir/postgresql.auto.conf" "$hba")
      for f in "${files[@]}"; do dbs_backup_file "$f"; done
      local addr=localhost; [[ "$mode" == public ]] && addr='*'
      if ! dbs_run_ok 'Changing listen_addresses' dbs_q "ALTER SYSTEM SET listen_addresses = '$addr';" ||
        ! dbs_pg_hba_write "$hba" "$src" "$mode"; then dbs_bind_rollback "${files[@]}"; return 1; fi;;
    mysql|mariadb)
      f="$(dbs_mycnf_file)" || { ui_error "No MySQL/MariaDB config directory found under $DBS_ETC."; return 1; }
      files=("$f"); dbs_backup_file "$f"
      local addr=127.0.0.1; [[ "$mode" == public ]] && addr=0.0.0.0
      dbs_mycnf_set bind-address "$addr" || { dbs_bind_rollback "${files[@]}"; return 1; };;
    mongodb)
      f="$DBS_MONGOD_CONF"
      opsforge_sudo grep -Eq '^[[:space:]]*(bindIp|bindIpAll):' "$f" 2>/dev/null ||
        { ui_error "No net.bindIp setting found in $f. Add one under net: and try again."; return 1; }
      files=("$f"); dbs_backup_file "$f"
      local addr=127.0.0.1; [[ "$mode" == public ]] && addr=0.0.0.0
      opsforge_sudo cat -- "$f" | sed -E "s/^([[:space:]]*)(bindIp|bindIpAll):.*/\\1bindIp: $addr/" | sec_write_root_file "$f" ||
        { dbs_bind_rollback "${files[@]}"; return 1; };;
    mssql)
      [[ -x "$DBS_MSSQL_CONF_BIN" ]] || { ui_error 'mssql-conf was not found.'; return 1; }
      local addr=127.0.0.1; [[ "$mode" == public ]] && addr=0.0.0.0
      opsforge_run mssql-conf opsforge_sudo "$DBS_MSSQL_CONF_BIN" set network.ipaddress "$addr" >/dev/null || return 1;;
  esac
  ui_info "Restarting $DBS_TARGET..."
  if dbs_restart_service && dbs_verify_bind "$mode"; then
    for f in "${files[@]}"; do dbs_discard_backup "$f"; done
    return 0
  fi
  ui_error "$(dbs_engine_label "$DBS_ENGINE") did not come back listening as intended. Restoring the previous settings."
  if [[ "$DBS_ENGINE" == mssql ]]; then opsforge_sudo "$DBS_MSSQL_CONF_BIN" unset network.ipaddress >/dev/null 2>&1 || true; fi
  dbs_bind_rollback "${files[@]}"
  dbs_restart_service >/dev/null 2>&1 || true
  dbs_refresh_binds
  return 1
}

dbs_bind_rollback() { local f; for f in "$@"; do dbs_restore_file "$f"; dbs_discard_backup "$f"; done; }

# ---------------------------------------------------------------- actions

# Remote clients connected now, as "user@client" lines.
dbs_remote_clients() {
  local user db client rest
  dbs_sessions_rows 2>/dev/null | while IFS=$'\t' read -r _ user db client rest; do
    if dbs_is_mysql "$DBS_ENGINE"; then local t="$db"; db="$client"; client="$t"; fi
    client="${client%:*}"; [[ "$DBS_ENGINE" == mongodb ]] && client="${client%:*}"
    [[ -z "$client" || "$client" == local || "$client" == localhost || "$client" == '<local machine>' ]] && continue
    dbs_is_loopback "$client" && continue
    printf '%s@%s\n' "${user:-?}" "$client"
  done | sort | uniq -c | awk '{print $2 " (" $1 ")"}'
}

dbs_exposure_show() {
  dbs_exposure
  printf '%s %s\n' "$(ui_dim 'Server:')" "$(dbs_engine_label "$DBS_ENGINE") on $(dbs_where)"
  printf '%s %s\n' "$(ui_dim 'Network access:')" "$DBS_EXPO_TEXT"
  if [[ "$DBS_KIND" == native ]]; then
    printf '%s %s\n' "$(ui_dim 'Firewall:')" "$(sec_fw_backend)$(sec_fw_active && printf ' (on)' || printf ' (off)')"
  fi
}

# Instructions for a container: its published ports decide its exposure.
dbs_docker_exposure_help() {
  local mode="$1" labels file svc dir mapping
  labels="$(docker_cli inspect --format '{{index .Config.Labels "com.docker.compose.project.config_files"}}|{{index .Config.Labels "com.docker.compose.service"}}|{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$DBS_TARGET" 2>/dev/null)"
  IFS='|' read -r file svc dir <<<"$labels"
  if [[ "$mode" == local ]]; then mapping="127.0.0.1:${DBS_PORT:-$DBS_CPORT}:$DBS_CPORT"; else mapping="${DBS_PORT:-$DBS_CPORT}:$DBS_CPORT"; fi
  ui_info 'Docker publishes container ports with its own firewall rules, ahead of UFW and firewalld, so a firewall rule does not change who can reach this container. The port mapping does.'
  if [[ -n "$file" && "$file" != '<no value>' ]]; then
    printf '\nIn %s, under services > %s > ports, use:\n  - "%s"\nthen run:  cd %s && docker compose up -d %s\n' "$file" "$svc" "$mapping" "$dir" "$svc"
  else
    printf '\nRecreate the container with:  -p %s\n(Its data survives only if it is in a volume. Check with: docker inspect %s)\n' "$mapping" "$DBS_TARGET"
  fi
  [[ "$mode" == local ]] || printf '\nAfter that, restrict who can connect with a DOCKER-USER iptables rule or a cloud firewall.\n'
}

# Who may connect? Prints a source address/subnet, or nothing for anyone.
dbs_ask_source() {
  local who src
  who="$(ui_choose 'Who may connect?' 'One IP address or subnet (recommended)' 'Anyone on the internet')" || return
  [[ "$who" == Anyone* ]] && return 0
  src="$(ui_input 'IP address or subnet (e.g. 203.0.113.10 or 10.0.0.0/24)' '')" || return
  sec_valid_ip "$src" || { ui_error "Not an IP address or subnet: $src"; return 1; }
  printf '%s' "$src"
}

dbs_make_public() {
  if [[ "$DBS_KIND" == docker ]]; then dbs_docker_exposure_help public; return 0; fi
  dbs_connect || return
  if [[ "$DBS_ENGINE" == mongodb ]]; then
    local auth; auth="$(dbs_q 'const o = adm.runCommand({getCmdLineOpts: 1}).parsed; out((o.security && o.security.authorization) || "disabled")' 2>/dev/null)"
    [[ "$auth" == enabled ]] || { ui_error 'MongoDB has authorization disabled, so anyone who can reach it could read and change all data. Turn on security.authorization in mongod.conf (after creating an admin user) first.'; return 1; }
  fi
  local src backend fw_on=0
  src="$(dbs_ask_source)" || return
  backend="$(sec_fw_backend)"; sec_fw_active && fw_on=1
  if ((fw_on == 0)); then
    ui_error "No firewall is on, so port $DBS_PORT will be open to every address$( [[ -n "$src" ]] && printf ', not only %s' "$src")."
    ui_info 'Turn the firewall on in Security > Firewall to limit who can connect.'
  fi
  if dbs_is_mysql "$DBS_ENGINE"; then
    local remote; remote="$(dbs_q "SELECT COUNT(*) FROM mysql.user WHERE Host NOT IN ('localhost', '127.0.0.1', '::1');" 2>/dev/null)"
    [[ "${remote:-0}" != 0 ]] || ui_info "No user may sign in from another host yet. Create one under Users with host % or the client's IP."
  fi
  local summary="Listen on all interfaces"
  [[ "$backend" == none ]] || summary+=", allow port $DBS_PORT/tcp from ${src:-anywhere} in $backend"
  [[ "$DBS_ENGINE" != postgresql ]] || summary+=", allow password sign-in from ${src:-any address} in pg_hba.conf"
  ui_confirm "$summary, then restart $DBS_TARGET?" || return "$UI_BACK"
  local opened=0
  if [[ "$backend" != none ]]; then
    dbs_fw_close "$DBS_PORT" || return 1
    dbs_fw_open "$DBS_PORT" "$src" || { ui_error 'Could not add the firewall rule. Nothing else was changed.'; return 1; }
    opened=1
  fi
  if ! dbs_bind_apply public "$src"; then
    ((opened == 0)) || dbs_fw_close "$DBS_PORT" || true
    dbs_audit make-public "${src:-anywhere}" failure
    return 1
  fi
  dbs_audit make-public "${src:-anywhere}"
  dbs_exposure; ui_success "Done. Network access: $DBS_EXPO_TEXT"
}

dbs_make_local() {
  if [[ "$DBS_KIND" == docker ]]; then dbs_docker_exposure_help local; return 0; fi
  dbs_connect || return
  local clients; clients="$(dbs_remote_clients)"
  if [[ -n "$clients" ]]; then
    ui_info 'These remote clients are connected now and will lose access:'
    printf '  %s\n' "$clients"
  else
    ui_info 'No remote clients are connected right now.'
  fi
  ui_confirm "Make $(dbs_engine_label "$DBS_ENGINE") listen on this server only and restart $DBS_TARGET?" || return "$UI_BACK"
  dbs_bind_apply local || { dbs_audit make-local '' failure; return 1; }
  if [[ "$(sec_fw_backend)" != none ]]; then
    dbs_fw_close "$DBS_PORT" || ui_info "Left the firewall rules for port $DBS_PORT in place."
  fi
  dbs_audit make-local
  dbs_exposure; ui_success "Done. Network access: $DBS_EXPO_TEXT"
}

dbs_public_menu() {
  while true; do
    dbs_exposure
    local c; c="$(UI_MENU_INTRO="  $(ui_dim 'Now:') $DBS_EXPO_TEXT" ui_menu 'Public access' 'Show details' \
      'Allow remote connections' 'Make local only')" || return 0
    case "$c" in
      'Show details') ui_action "$c" dbs_exposure_show;;
      'Allow remote connections') ui_action "$c" dbs_make_public;;
      'Make local only') ui_action "$c" dbs_make_local;;
    esac
  done
}
