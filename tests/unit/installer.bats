#!/usr/bin/env bats
# install.sh: options, questions and the tool step. Tools and downloads are
# stubbed: see tests/unit/helpers/deps-sandbox.bash.

load helpers/deps-sandbox

setup() {
  deps_sandbox_setup
  export OPFORGE_INSTALLER_TTY="$TEST_TMP/no-tty"
  source "$ROOT/install.sh"
  SOURCE="$ROOT"
  VERSION=v9.9.9
  # Required tools are present; Docker and Caddy are not.
  fake_tool curl 'curl 8'; fake_tool git 'git 2'; fake_tool jq 'jq-1.7'; fake_tool flock 'flock 2'
  fake_tool gum 'gum version v0.17.0'; fake_tool yq 'yq (https://github.com/mikefarah/yq/) version v4.45.4'
  docker_script; caddy_repo
}

teardown() { deps_sandbox_teardown; }

@test "options turn off Docker, Caddy, all tools, and questions" {
  parse_args --no-docker --no-caddy --yes
  [ "$WANT_DOCKER" = 0 ] && [ "$WANT_CADDY" = 0 ] && [ "$ASSUME_YES" = 1 ]
  parse_args --no-tools
  [ "$WANT_TOOLS" = 0 ]
}

@test "an unknown option is refused" {
  run parse_args --bogus
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown option: --bogus"* ]]
}

@test "--tools-only and --no-tools together are refused" {
  run parse_args --tools-only --no-tools
  [ "$status" -eq 1 ]
}

@test "--help prints usage" {
  run parse_args --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--no-docker"* && "$output" == *"--tools-only"* ]]
}

@test "without a terminal, Docker and Caddy are installed" {
  run install_tools
  [ "$status" -eq 0 ]
  [[ "$output" == *"Checking tools: curl git jq flock yq gum docker caddy"* ]]
  [[ "$output" == *"docker  installed"* && "$output" == *"caddy   installed"* ]]
}

@test "answering no on the terminal skips Docker and Caddy" {
  printf 'n\n' > "$OPFORGE_INSTALLER_TTY"
  run install_tools
  [ "$status" -eq 0 ]
  [[ "$output" == *"Install Docker Engine"* ]]
  [[ "$output" == *"Checking tools: curl git jq flock yq gum"$'\n'* ]]
  [ ! -e "$TOOLS/docker" ] && [ ! -e "$TOOLS/caddy" ]
}

@test "pressing Enter on the terminal means yes" {
  printf '\n' > "$OPFORGE_INSTALLER_TTY"
  run install_tools
  [ "$status" -eq 0 ]
  [ -x "$TOOLS/docker" ] && [ -x "$TOOLS/caddy" ]
}

@test "--yes does not ask" {
  printf 'n\n' > "$OPFORGE_INSTALLER_TTY"
  ASSUME_YES=1
  run install_tools
  [[ "$output" != *"Install Docker Engine"* ]]
  [ -x "$TOOLS/docker" ]
}

@test "--no-docker installs Caddy but not Docker" {
  parse_args --no-docker
  run install_tools
  [ "$status" -eq 0 ]
  [ ! -e "$TOOLS/docker" ] && [ -x "$TOOLS/caddy" ]
  ! grep -q get.docker.com "$CALLS"
}

@test "a tool that is already installed is not asked about" {
  fake_tool docker 'Docker version 28.0.0'
  printf 'n\n' > "$OPFORGE_INSTALLER_TTY"
  run install_tools
  [[ "$output" != *"Install Docker Engine"* ]]
  [[ "$output" == *"docker  already installed: Docker version 28.0.0"* ]]
}

@test "a failed tool makes the step fail and names it" {
  rm "$FIX/get.docker.com"
  run install_tools
  [ "$status" -eq 1 ]
  [[ "$output" == *"Could not install: docker"* ]]
  [ -x "$TOOLS/caddy" ]
}

@test "a release without core/deps.sh is installed without tools" {
  SOURCE="$TEST_TMP/old-release"; mkdir -p "$SOURCE"
  run install_tools
  [ "$status" -eq 0 ]
  [[ "$output" == *"predates automatic tool installation"* ]]
}

# The full installer needs root (it checks EUID), so this runs where root is
# available and is skipped elsewhere.
@test "end to end: install OpsForge and tools from a release, then --tools-only" {
  (( EUID == 0 )) || skip 'needs root'
  rm "$TOOLS/gum" "$TOOLS/yq"; gum_release x86_64; yq_release amd64
  mkdir -p "$TEST_TMP/src"; cp -a "$ROOT/." "$TEST_TMP/src/"; rm -rf "$TEST_TMP/src/.git"
  echo 9.9.9 > "$TEST_TMP/src/VERSION"
  tar -czf "$FIX/opsforge-v9.9.9.tar.gz" -C "$TEST_TMP/src" .
  ( cd "$FIX" && sha256sum opsforge-v9.9.9.tar.gz > SHA256SUMS )
  export OPFORGE_VERSION=v9.9.9 OPFORGE_PREFIX="$TEST_TMP/opt/opsforge" OPFORGE_BIN_DIR="$TEST_TMP/bin"
  run bash "$ROOT/install.sh" --no-caddy
  [ "$status" -eq 0 ]
  [ -L "$TEST_TMP/bin/opsforge" ] && [ -f "$TEST_TMP/opt/opsforge/core/deps.sh" ]
  [ -x "$TOOLS/gum" ] && [ -x "$TOOLS/yq" ] && [ -x "$TOOLS/docker" ] && [ ! -e "$TOOLS/caddy" ]
  [[ "$output" == *"Done. Run: opsforge"* ]]

  run bash "$ROOT/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"rerun with --tools-only"* ]]

  run bash "$ROOT/install.sh" --tools-only
  [ "$status" -eq 0 ]
  [[ "$output" == *"docker  already installed"* && "$output" == *"caddy   installed"* ]]
}
