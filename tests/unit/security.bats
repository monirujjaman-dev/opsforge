#!/usr/bin/env bats
# Security menu: firewall, Fail2Ban, SSH port and root login, with the lockout
# safeguards. sshd, systemctl, ss, ufw, firewall-cmd and fail2ban-client are
# stubs that log their calls; sshd -T and ss read the test's sshd_config, so a
# "reload" changes which ports appear to listen.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TEST_TMP="$(mktemp -d)"
  export OPSFORGE_ROOT="$ROOT" NO_COLOR=1 CALLS="$TEST_TMP/calls.log" ANSWERS="$TEST_TMP/answers"
  export OPFORGE_LOG_DIR="$TEST_TMP/log" OPFORGE_DATA_DIR="$TEST_TMP/data"
  export SEC_SSHD_CONFIG="$TEST_TMP/etc/ssh/sshd_config" SEC_SSHD_DROPIN_DIR="$TEST_TMP/etc/ssh/sshd_config.d"
  export SEC_F2B_JAIL="$TEST_TMP/etc/fail2ban/jail.d/opsforge-sshd.local" SEC_OS_RELEASE="$TEST_TMP/os-release"
  export SEC_LISTEN_WAIT=0 SSHD_T_RC=0 RELOAD_RC=0 UFW_STATE=inactive UFW_ALLOW_RC=0 F2B_TEST_RC=0 PASSWORD_AUTH=no
  unset SSH_CONNECTION SEC_FW_BACKEND
  mkdir -p "$TEST_TMP/bin" "$OPFORGE_LOG_DIR" "$OPFORGE_DATA_DIR/state" "$SEC_SSHD_DROPIN_DIR" "$(dirname "$SEC_F2B_JAIL")"
  printf 'ID=ubuntu\nID_LIKE=debian\n' > "$SEC_OS_RELEASE"
  printf '%s\n' 'Include /etc/ssh/sshd_config.d/*.conf' '#Port 22' 'Port 22' 'PermitRootLogin yes' \
    'PasswordAuthentication no' 'Match User backup' '    PermitRootLogin no' > "$SEC_SSHD_CONFIG"
  : > "$ANSWERS"

  stub() { printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "%s" "$*" >> "$CALLS"\n%s\n' "$1" "$2" > "$TEST_TMP/bin/$1"; chmod +x "$TEST_TMP/bin/$1"; }
  # Each gum choose/input/confirm takes the next line of $ANSWERS.
  stub gum 'case "$1" in
  style) printf "%s\n" "${@: -1}";;
  choose|input|confirm) a="$(head -n1 "$ANSWERS")"; sed -i 1d "$ANSWERS"
    [[ "$a" == ESC ]] && exit 1
    if [[ "$1" == confirm ]]; then [[ "$a" == yes ]]; exit; fi
    printf "%s\n" "$a";;
esac'
  # sshd -T reports the active Port lines (outside Match) and the first PermitRootLogin.
  stub sshd 'if [[ "$1" == -t ]]; then exit "$SSHD_T_RC"; fi
awk -v pw="$PASSWORD_AUTH" '"'"'
  /^[[:space:]]*#/ {next} tolower($1)=="match" {m=1}
  !m && tolower($1)=="port" {print "port " $2; p=1}
  !m && tolower($1)=="permitrootlogin" && !r {r=tolower($2)}
  END { if (!p) print "port 22"; print "permitrootlogin " (r ? r : "without-password"); print "passwordauthentication " pw }
'"'"' "$SEC_SSHD_CONFIG"'
  stub systemctl 'case "$1" in
  is-active) [[ "$*" == *ssh.service* ]];;
  reload|restart) [[ "$RELOAD_RC" == 0 ]] || exit "$RELOAD_RC"
    "$(dirname "$0")/sshd" -T | awk '"'"'$1=="port"{print "LISTEN 0 128 0.0.0.0:" $2 " 0.0.0.0:*"}'"'"' > "$SS_FILE";;
esac'
  export SS_FILE="$TEST_TMP/ss.out"
  printf 'LISTEN 0 128 0.0.0.0:22 0.0.0.0:*\nLISTEN 0 511 0.0.0.0:80 0.0.0.0:*\n' > "$SS_FILE"
  stub ss 'cat "$SS_FILE"'
  stub ufw 'case "$1" in
  status) echo "Status: $UFW_STATE";;
  allow) exit "$UFW_ALLOW_RC";;
esac'
  stub firewall-cmd '[[ "$1" == --state ]] && { echo "not running"; exit 252; }; exit 0'
  stub firewall-offline-cmd 'exit 0'
  stub fail2ban-client 'case "$1" in
  -t) exit "$F2B_TEST_RC";;
  ping) exit 0;;
  status) if [[ -z "${2:-}" ]]; then printf "Status\n|- Number of jail:\t2\n\`- Jail list:\tsshd, nginx-http-auth\n"
          elif [[ "$2" == sshd ]]; then printf "   \`- Banned IP list:\t203.0.113.7 198.51.100.2\n"
          else printf "   \`- Banned IP list:\t\n"; fi;;
esac'
  export PATH="$TEST_TMP/bin:$PATH"

  source "$ROOT/core/common.sh"
  source "$ROOT/core/logger.sh"
  source "$ROOT/core/executor.sh"
  source "$ROOT/ui/ui.sh"
  source "$ROOT/modules/security/security.sh"
  opsforge_sudo() { "$@"; }
  sec_has_systemd() { return 0; }
  ui_pause() { :; }
  IFS=$'\n\t'
}

teardown() { rm -rf "$TEST_TMP"; }

answers() { printf '%s\n' "$@" > "$ANSWERS"; }
called() { grep -n -- "$1" "$CALLS" | head -1 | cut -d: -f1; }

# ---------------------------------------------------------------- helpers

@test "ports, port specs and IPs are validated" {
  sec_valid_port 22; sec_valid_port 65535
  ! sec_valid_port 0; ! sec_valid_port 65536; ! sec_valid_port 22a; ! sec_valid_port ''
  [ "$(sec_fw_parse_spec 443/tcp)" = 443/tcp ]
  [ "$(sec_fw_parse_spec 6000-6010/udp)" = 6000-6010/udp ]
  ! sec_fw_parse_spec 6010-6000/tcp; ! sec_fw_parse_spec '22;rm/tcp'; ! sec_fw_parse_spec 22/icmp
  sec_fw_spec_covers 20-30/tcp 22; ! sec_fw_spec_covers 20-30/udp 22; ! sec_fw_spec_covers 80/tcp 22
  sec_valid_ip 203.0.113.7; sec_valid_ip 10.0.0.0/8; sec_valid_ip 2001:db8::1
  ! sec_valid_ip 'a;b'; ! sec_valid_ip abc
}

@test "distribution family comes from os-release" {
  [ "$(sec_os_family)" = debian ]
  printf 'ID="rocky"\nID_LIKE="rhel centos fedora"\n' > "$SEC_OS_RELEASE"
  [ "$(sec_os_family)" = rhel ]
}

@test "the current session's port is always protected" {
  export SSH_CONNECTION='203.0.113.7 50000 10.0.0.5 2222'
  [ "$(sec_ssh_guard_ports | sec_csv)" = 22,2222 ]
  [ "$(sec_session_client_ip)" = 203.0.113.7 ]
}

# ---------------------------------------------------------------- sshd_config

@test "the managed block goes first and replaces other Port lines" {
  run sec_sshd_render 22,2222 '' < "$SEC_SSHD_CONFIG"
  [ "${lines[0]}" = "$SEC_BLOCK_BEGIN" ]
  [[ "$output" == *$'Port 22\nPort 2222'* ]]
  [[ "$output" == *'#opsforge# Port 22'* ]]
  [[ "$output" == *$'\n#Port 22\n'* ]]
  [[ "$output" == *$'\nPermitRootLogin yes\n'* ]]
}

@test "rendering again replaces the block and keeps what it already manages" {
  sec_sshd_render 2222 '' < "$SEC_SSHD_CONFIG" > "$TEST_TMP/a"
  sec_sshd_render '' no < "$TEST_TMP/a" > "$TEST_TMP/b"
  [ "$(grep -c "$SEC_BLOCK_BEGIN" "$TEST_TMP/b")" -eq 1 ]
  grep -qx 'Port 2222' "$TEST_TMP/b"
  grep -qx 'PermitRootLogin no' "$TEST_TMP/b"
  grep -qx '#opsforge# PermitRootLogin yes' "$TEST_TMP/b"
  # Match blocks are left alone.
  grep -qx '    PermitRootLogin no' "$TEST_TMP/b"
  ! grep -qx '#opsforge#     PermitRootLogin no' "$TEST_TMP/b"
}

@test "a config rejected by sshd -t is not installed or reloaded" {
  cp "$SEC_SSHD_CONFIG" "$TEST_TMP/before"
  SSHD_T_RC=1 run sec_sshd_set 2222 ''
  [ "$status" -ne 0 ]
  cmp "$SEC_SSHD_CONFIG" "$TEST_TMP/before"
  ! grep -q '^systemctl reload' "$CALLS"
}

@test "a failed reload restores the previous config" {
  cp "$SEC_SSHD_CONFIG" "$TEST_TMP/before"
  RELOAD_RC=1 run sec_sshd_set 2222 ''
  [ "$status" -ne 0 ]
  cmp "$SEC_SSHD_CONFIG" "$TEST_TMP/before"
  [[ "$output" == *Restoring* ]]
}

# ---------------------------------------------------------------- SSH port

@test "changing the port opens it in the firewall before sshd and keeps the old port" {
  printf '[sshd]\nenabled = true\nport = 22\nmaxretry = 3\nfindtime = 5m\nbantime = 2h\nignoreip = 127.0.0.1/8 ::1 10.0.0.9\n' > "$SEC_F2B_JAIL"
  answers 2222 yes ESC
  run sec_ssh_port_change
  [ "$status" -eq 0 ]
  grep -qx 'Port 22' "$SEC_SSHD_CONFIG"; grep -qx 'Port 2222' "$SEC_SSHD_CONFIG"
  [ "$(called 'ufw allow 2222/tcp')" -lt "$(called 'systemctl reload ssh.service')" ]
  [ "$(called 'sshd -t -f')" -lt "$(called 'systemctl reload ssh.service')" ]
  grep -qx 'port = 22,2222' "$SEC_F2B_JAIL"
  grep -qx 'maxretry = 3' "$SEC_F2B_JAIL"
  grep -q '10.0.0.9' "$SEC_F2B_JAIL"
  grep -qx 'new=2222' "$OPFORGE_DATA_DIR/state/ssh-port-change"
  [[ "$output" == *'ssh -p 2222'* ]]
  [[ "$output" == *'Both ports stay open'* ]]
}

@test "confirming the new port closes the old one" {
  answers 2222 yes 'Yes: keep 2222 and close 22'
  run sec_ssh_port_change
  [ "$status" -eq 0 ]
  grep -qx 'Port 2222' "$SEC_SSHD_CONFIG"
  ! grep -qx 'Port 22' "$SEC_SSHD_CONFIG"
  grep -q 'ufw delete allow 22/tcp' "$CALLS"
  [ ! -e "$OPFORGE_DATA_DIR/state/ssh-port-change" ]
}

@test "a failed test connection goes back to the old port and closes the new one" {
  answers 2222 yes 'No: go back to 22'
  run sec_ssh_port_change
  [ "$status" -eq 0 ]
  grep -qx 'Port 22' "$SEC_SSHD_CONFIG"
  ! grep -qx 'Port 2222' "$SEC_SSHD_CONFIG"
  grep -q 'ufw delete allow 2222/tcp' "$CALLS"
}

@test "a pending change can be finished from a later session" {
  answers 2222 yes ESC
  sec_ssh_port_change >/dev/null
  answers 'Yes: keep 2222 and close 22'
  run sec_ssh_port_change
  [[ "$output" == *'waiting for confirmation'* ]]
  ! grep -qx 'Port 22' "$SEC_SSHD_CONFIG"
}

@test "the port change stops when the firewall can't open the new port" {
  cp "$SEC_SSHD_CONFIG" "$TEST_TMP/before"
  answers 2222 yes
  UFW_ALLOW_RC=1 run sec_ssh_port_change
  [ "$status" -ne 0 ]
  cmp "$SEC_SSHD_CONFIG" "$TEST_TMP/before"
}

@test "a port used by another service is refused" {
  answers 80
  run sec_ssh_port_change
  [ "$status" -ne 0 ]
  [[ "$output" == *'already used'* ]]
}

@test "a Port line in a drop-in blocks the change" {
  echo 'Port 22' > "$SEC_SSHD_DROPIN_DIR/50-cloud.conf"
  run sec_ssh_port_change
  [ "$status" -ne 0 ]
  [[ "$output" == *'50-cloud.conf also sets Port'* ]]
}

# ---------------------------------------------------------------- root login

@test "root login can't be disabled without another sudo user who can SSH in" {
  sec_admin_candidates() { :; }
  cp "$SEC_SSHD_CONFIG" "$TEST_TMP/before"
  answers 'Disable root login'
  run sec_root_login
  [ "$status" -ne 0 ]
  [[ "$output" == *'lock you out'* ]]
  cmp "$SEC_SSHD_CONFIG" "$TEST_TMP/before"
}

@test "root login is disabled once a tested sudo user exists" {
  sec_admin_candidates() { echo 'deploy (key)'; }
  answers 'Disable root login' 'deploy (key)' yes
  run sec_root_login
  [ "$status" -eq 0 ]
  grep -qx 'PermitRootLogin no' "$SEC_SSHD_CONFIG"
  [ "$(sec_sshd_value permitrootlogin)" = no ]
}

@test "answering that the other account is untested changes nothing" {
  sec_admin_candidates() { echo 'deploy (key)'; }
  cp "$SEC_SSHD_CONFIG" "$TEST_TMP/before"
  answers 'Disable root login' 'deploy (key)' no
  run sec_root_login
  cmp "$SEC_SSHD_CONFIG" "$TEST_TMP/before"
}

@test "SSH access is a key in authorized_keys or a password when passwords are allowed" {
  home="$TEST_TMP/home/deploy"; mkdir -p "$home/.ssh"
  ! sec_user_ssh_method deploy "$home"
  echo 'from="10.0.0.1" ssh-ed25519 AAAAC3Nz deploy@laptop' > "$home/.ssh/authorized_keys"
  [ "$(sec_user_ssh_method deploy "$home")" = key ]
  rm "$home/.ssh/authorized_keys"
  getent() { [[ "$1" == shadow ]] && echo 'deploy:$6$salt$hash:19000::::::'; }
  ! sec_user_ssh_method deploy "$home"
  PASSWORD_AUTH=yes
  [ "$(sec_user_ssh_method deploy "$home")" = password ]
  getent() { [[ "$1" == shadow ]] && echo 'deploy:!:19000::::::'; }
  ! sec_user_ssh_method deploy "$home"
}

# ---------------------------------------------------------------- firewall

@test "enabling the firewall allows every SSH port first" {
  export SSH_CONNECTION='203.0.113.7 50000 10.0.0.5 2222'
  answers yes
  run sec_fw_enable
  [ "$status" -eq 0 ]
  [ "$(called 'ufw allow 22/tcp')" -lt "$(called 'ufw --force enable')" ]
  [ "$(called 'ufw allow 2222/tcp')" -lt "$(called 'ufw --force enable')" ]
}

@test "the firewall stays off if an SSH port can't be allowed" {
  answers yes
  UFW_ALLOW_RC=1 run sec_fw_enable
  [ "$status" -ne 0 ]
  ! grep -q 'ufw --force enable' "$CALLS"
}

@test "firewalld gets the SSH port offline before it starts" {
  printf 'ID=rocky\nID_LIKE="rhel centos fedora"\n' > "$SEC_OS_RELEASE"
  rm "$TEST_TMP/bin/ufw"
  printf 'Port 2200\n' > "$SEC_SSHD_CONFIG"
  answers yes
  run sec_fw_enable
  [ "$status" -eq 0 ]
  [ "$(called 'firewall-offline-cmd --add-port=2200/tcp')" -lt "$(called 'systemctl enable --now firewalld')" ]
}

@test "a rule covering an SSH port can't be blocked or removed" {
  answers 20-30 tcp
  run sec_fw_rule_action deny
  [ "$status" -ne 0 ]
  [[ "$output" == *'SSH port 22'* ]]
  ! grep -q 'ufw deny' "$CALLS"
  answers 22 'tcp and udp'
  run sec_fw_rule_action remove
  [ "$status" -ne 0 ]
}

@test "allowing and blocking ordinary ports uses the backend's syntax" {
  answers 6000-6010 'tcp and udp'
  run sec_fw_rule_action allow
  [ "$status" -eq 0 ]
  grep -q 'ufw allow 6000:6010/tcp comment OpsForge' "$CALLS"
  grep -q 'ufw allow 6000:6010/udp comment OpsForge' "$CALLS"
  answers 3306 tcp
  run sec_fw_rule_action deny
  grep -q 'ufw deny 3306/tcp' "$CALLS"
}

# ---------------------------------------------------------------- Fail2Ban

@test "the SSH jail lists the ports, limits and never-ban IPs" {
  run sec_f2b_render_jail 22,2222 5 10m 1h '203.0.113.7 10.0.0.0/8'
  [[ "$output" == *$'[sshd]\nenabled = true\nport = 22,2222\nmaxretry = 5\nfindtime = 10m\nbantime = 1h'* ]]
  [[ "$output" == *'ignoreip = 127.0.0.1/8 ::1 203.0.113.7 10.0.0.0/8'* ]]
}

@test "configuring SSH protection suggests the session IP and validates input" {
  export SSH_CONNECTION='203.0.113.7 50000 10.0.0.5 22'
  answers 4 15m 1d '203.0.113.7'
  run sec_f2b_configure
  [ "$status" -eq 0 ]
  grep -qx 'maxretry = 4' "$SEC_F2B_JAIL"; grep -qx 'bantime = 1d' "$SEC_F2B_JAIL"
  grep -q '203.0.113.7' "$SEC_F2B_JAIL"
  grep -q 'fail2ban-client reload' "$CALLS"
  answers 4 15m forever
  run sec_f2b_configure
  [ "$status" -ne 0 ]
}

@test "a jail rejected by fail2ban-client -t is rolled back" {
  printf 'old jail\n' > "$SEC_F2B_JAIL"
  F2B_TEST_RC=1 run sec_f2b_set_ports 2222
  [ "$status" -ne 0 ]
  [ "$(cat "$SEC_F2B_JAIL")" = 'old jail' ]
}

@test "banned IPs are listed per jail and unbanned from the right jail" {
  run sec_f2b_banned_list
  [[ "$output" == *'sshd             203.0.113.7'* ]]
  [[ "$output" == *'198.51.100.2'* ]]
  answers '198.51.100.2  (sshd)'
  run sec_f2b_unban
  [ "$status" -eq 0 ]
  grep -q 'fail2ban-client set sshd unbanip 198.51.100.2' "$CALLS"
}

# ---------------------------------------------------------------- menu

@test "Security is on the main menu" {
  grep -q "'Security' 'System check'" "$ROOT/modules/menu.sh"
  grep -q "Security) ui_open 'Security' security_menu" "$ROOT/modules/menu.sh"
}

@test "if sshd stops listening on the new port, the old port is put back" {
  answers 2222 yes 'Yes: keep 2222 and close 22'
  n=0; sec_wait_listening() { n=$((n + 1)); ((n == 1)); }
  run sec_ssh_port_change
  [ "$status" -ne 0 ]
  grep -qx 'Port 22' "$SEC_SSHD_CONFIG"; grep -qx 'Port 2222' "$SEC_SSHD_CONFIG"
  ! grep -q 'ufw delete allow 22/tcp' "$CALLS"
}
