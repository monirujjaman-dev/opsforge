#!/usr/bin/env bats
# Docker module, with stubbed docker, sudo, systemctl and Gum prompts.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TEST_TMP="$(mktemp -d)"
  export OPSFORGE_ROOT="$ROOT" OPFORGE_LOG_DIR="$TEST_TMP/log" DOCKER_LOG="$TEST_TMP/docker.log"
  mkdir -p "$TEST_TMP/bin" "$OPFORGE_LOG_DIR"
  touch "$OPFORGE_LOG_DIR/opsforge.log" "$OPFORGE_LOG_DIR/audit.log" "$DOCKER_LOG"
  export STUB_PS=$'web|running|nginx:1.27\ndb|exited|postgres:16' STUB_STATE=running STUB_INFO_RC=0

  cat > "$TEST_TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DOCKER_LOG"
case "$1" in
  info) exit "$STUB_INFO_RC";;
  ps) printf '%s\n' "$STUB_PS" | sed '/^$/d';;
  container) [[ "$2" == inspect ]] && printf '%s\n' "$STUB_STATE";;
esac
exit 0
STUB
  cat > "$TEST_TMP/bin/sudo" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == -- ]] && shift
printf 'SUDO %s\n' "$*" >> "$DOCKER_LOG"
"$@"
STUB
  cat > "$TEST_TMP/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "$DOCKER_LOG"
STUB
  chmod +x "$TEST_TMP/bin/"*
  export PATH="$TEST_TMP/bin:$PATH"

  source "$ROOT/core/common.sh"
  source "$ROOT/core/logger.sh"
  source "$ROOT/core/executor.sh"
  # Gum stand-ins: answers come from CHOICES (one per line, consumed in order) and CONFIRM.
  printf '' > "$TEST_TMP/choices"
  ui_choose() {
    local answer; answer="$(head -1 "$TEST_TMP/choices")"; sed -i 1d "$TEST_TMP/choices"
    [[ -n "$answer" ]] || return 1
    local opt; for opt in "${@:2}"; do [[ "$opt" == "$answer"* ]] && { printf '%s' "$opt"; return 0; }; done
    return 1
  }
  UI_BACK=10
  ui_confirm() { printf 'CONFIRM %s\n' "$1" >> "$DOCKER_LOG"; [[ "${CONFIRM:-no}" == yes ]]; }
  ui_header() { printf '%s\n' "$1"; }
  ui_pause() { :; }
  ui_info() { printf '%s\n' "$*"; }
  ui_error() { printf 'ERROR: %s\n' "$*"; }
  ui_success() { printf 'OK: %s\n' "$*"; }
  source "$ROOT/modules/docker/docker.sh"
}

bats_require_minimum_version 1.5.0

teardown() { rm -rf "$TEST_TMP"; }

choose() { printf '%s\n' "$@" > "$TEST_TMP/choices"; }

@test "container picker returns the bare container name" {
  choose 'db  ('
  run docker_select_container
  [ "$status" -eq 0 ]
  [ "$output" = db ]
}

@test "container picker reports when there are no containers" {
  STUB_PS=''
  run docker_select_container
  [ "$status" -eq 3 ]
  [[ "$output" == *"No containers found"* ]]
}

@test "container names with shell metacharacters are rejected" {
  run docker_container_action 'web;reboot' start
  [ "$status" -eq 2 ]
  ! grep -q '^start' "$DOCKER_LOG"
}

@test "stopping a container asks first and does nothing when declined" {
  run docker_container_action web stop
  [ "$status" -eq "$UI_BACK" ]
  grep -q '^CONFIRM Stop web?' "$DOCKER_LOG"
  ! grep -q '^stop web' "$DOCKER_LOG"
}

@test "stopping a container runs docker stop when confirmed" {
  CONFIRM=yes run docker_container_action web stop
  [ "$status" -eq 0 ]
  grep -q '^stop web$' "$DOCKER_LOG"
  grep -q 'docker-stop:web' "$OPFORGE_LOG_DIR/audit.log"
}

@test "removing a running container needs confirmation and then forces" {
  run docker_container_action web remove
  ! grep -q '^rm' "$DOCKER_LOG"
  CONFIRM=yes run docker_container_action web remove
  [ "$status" -eq 0 ]
  grep -q '^rm -f web$' "$DOCKER_LOG"
}

@test "removing a stopped container does not force" {
  STUB_STATE=exited CONFIRM=yes run docker_container_action db remove
  [ "$status" -eq 0 ]
  grep -q '^rm db$' "$DOCKER_LOG"
}

@test "shell refuses a stopped container" {
  STUB_STATE=exited run docker_container_action db shell
  [ "$status" -eq 1 ]
  ! grep -q '^exec' "$DOCKER_LOG"
}

@test "shell prefers bash and falls back to sh" {
  run docker_container_action web shell
  grep -q '^exec -it web sh -c .*exec bash.*exec sh' "$DOCKER_LOG"
}

@test "volume prune warns about data loss and needs confirmation" {
  choose 'Unused volumes'
  run docker_prune
  grep -q 'CONFIRM .*Data in them' "$DOCKER_LOG"
  ! grep -q '^volume prune' "$DOCKER_LOG"
  choose 'Unused volumes'
  CONFIRM=yes run docker_prune
  grep -q '^volume prune -a -f$' "$DOCKER_LOG"
}

@test "docker runs through sudo when the user cannot reach the socket" {
  STUB_INFO_RC=1
  _docker_use_sudo=''
  docker_is_root() { return 1; }
  docker_cli ps -a >/dev/null
  grep -q '^SUDO docker ps -a$' "$DOCKER_LOG"
}

@test "stopping the engine also stops the socket, after confirmation" {
  run docker_engine_service stop
  ! grep -q 'systemctl stop' "$DOCKER_LOG"
  CONFIRM=yes run docker_engine_service stop
  [ "$status" -eq 0 ]
  grep -q 'systemctl stop docker.socket docker.service' "$DOCKER_LOG"
}

@test "install is skipped when docker is already installed" {
  run docker_engine_install
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
  ! grep -q CONFIRM "$DOCKER_LOG"
}

@test "installing Docker uses the installer's shared code" {
  docker_installed() { return 1; }
  mkdir -p "$TEST_TMP/root/core"
  printf 'deps_install_docker() { echo deps_install_docker >> "$DOCKER_LOG"; }\n' > "$TEST_TMP/root/core/deps.sh"
  OPSFORGE_ROOT="$TEST_TMP/root" CONFIRM=yes SUDO_USER=root run docker_engine_install
  [ "$status" -eq 0 ]
  grep -q '^CONFIRM Install Docker Engine' "$DOCKER_LOG"
  grep -q '^deps_install_docker' "$DOCKER_LOG"
}

@test "a failed Docker install is reported" {
  docker_installed() { return 1; }
  mkdir -p "$TEST_TMP/root/core"
  printf 'deps_install_docker() { return 1; }\n' > "$TEST_TMP/root/core/deps.sh"
  OPSFORGE_ROOT="$TEST_TMP/root" CONFIRM=yes run docker_engine_install
  [ "$status" -eq 1 ]
  [[ "$output" == *"Docker installation failed"* ]]
}

@test "missing docker gives a clear message" {
  docker_installed() { return 1; }
  run -127 docker_containers_list
  [ "$status" -eq 127 ]
  [[ "$output" == *"not installed"* ]]
}

@test "the main menu offers Docker" {
  grep -q "Docker) ui_open 'Docker' docker_menu" "$ROOT/modules/menu.sh"
}

@test "following logs leaves the console's Ctrl+C trap alone" {
  trap 'printf x' INT
  docker_follow true >/dev/null
  [[ "$(trap -p INT)" == *"printf x"* ]]
  trap - INT
}
