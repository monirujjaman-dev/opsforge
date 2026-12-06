#!/usr/bin/env bats
# core/deps.sh installs the tools OpsForge needs. Everything external is
# stubbed: see tests/unit/helpers/deps-sandbox.bash.

load helpers/deps-sandbox

setup() {
  deps_sandbox_setup
  source "$ROOT/core/deps.sh"
}

teardown() { deps_sandbox_teardown; }

@test "tools that are already installed are skipped" {
  fake_tool jq 'jq-1.7'
  fake_tool gum 'gum version v0.16.0'
  run deps_ensure jq gum
  [ "$status" -eq 0 ]
  [[ "$output" == *"[1/2] jq      already installed: jq-1.7"* ]]
  [[ "$output" == *"[2/2] gum     already installed: gum version v0.16.0"* ]]
  [ ! -s "$CALLS" ]
}

@test "distribution packages are installed with apt, updating the index once" {
  run deps_ensure jq git flock
  [ "$status" -eq 0 ]
  [[ "$output" == *"jq      installed: jq 1.0"* ]]
  [[ "$output" == *"flock   installed: flock from util-linux"* ]]
  [ "$(grep -c 'apt-get update' "$CALLS")" -eq 1 ]
  grep -q 'apt-get install -y -q util-linux' "$CALLS"
}

@test "dnf is used when apt-get is missing" {
  rm "$STUBS/apt-get"
  run deps_ensure git
  [ "$status" -eq 0 ]
  grep -q '^dnf install -y -q git' "$CALLS"
}

@test "gum is installed from the pinned release for amd64 after checking its checksum" {
  gum_release x86_64
  run deps_ensure gum
  [ "$status" -eq 0 ]
  [[ "$output" == *"gum     installed: gum version v0.17.0"* ]]
  grep -q 'curl .*gum/releases/download/v0.17.0/gum_0.17.0_Linux_x86_64.tar.gz' "$CALLS"
  [ -x "$TOOLS/gum" ]
}

@test "gum uses the arm64 asset on aarch64" {
  export UNAME_M=aarch64
  gum_release arm64
  run deps_ensure gum
  [ "$status" -eq 0 ]
  grep -q 'gum_0.17.0_Linux_arm64.tar.gz' "$CALLS"
}

@test "gum with a wrong checksum is not installed" {
  gum_release x86_64
  printf '%s  gum_0.17.0_Linux_x86_64.tar.gz\n' "$(printf '0%.0s' {1..64})" > "$FIX/checksums.txt"
  run deps_ensure gum
  [ "$status" -eq 1 ]
  [[ "$output" == *"gum     FAILED"* ]]
  [[ "$output" == *"Checksum mismatch"* ]]
  [ ! -e "$TOOLS/gum" ]
}

@test "an unsupported CPU fails cleanly" {
  export UNAME_M=riscv64
  run deps_install_gum
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unsupported CPU architecture: riscv64"* ]]
}

@test "yq is the Mike Farah binary, checked against the SHA-256 column" {
  yq_release amd64
  run deps_ensure yq
  [ "$status" -eq 0 ]
  [[ "$output" == *"yq      installed: yq (https://github.com/mikefarah/yq/) version v4.45.4"* ]]
  grep -q 'curl .*mikefarah/yq/releases/latest/download/yq_linux_amd64' "$CALLS"
  ! grep -q snap "$CALLS"
}

@test "yq with a wrong SHA-256 is refused even if another column matches" {
  yq_release amd64
  good="$(sha "$FIX/yq_linux_amd64")"
  printf 'yq_linux_amd64  %s %s %s %s\n' "$good" "$good" "$(printf '0%.0s' {1..64})" "$good" > "$FIX/checksums"
  run deps_ensure yq
  [ "$status" -eq 1 ]
  [ ! -e "$TOOLS/yq" ]
}

@test "the Python yq does not count as yq and gets replaced" {
  mkdir -p "$TEST_TMP/usr-bin"; export PATH="$PATH:$TEST_TMP/usr-bin"
  fake_tool yq 'yq 3.4.3' "$TEST_TMP/usr-bin"
  yq_release amd64
  run deps_ensure yq
  [ "$status" -eq 0 ]
  [[ "$output" == *"installing"* ]]
  [ "$(command -v yq)" = "$TOOLS/yq" ]
}

@test "yq install fails when another yq still comes first in PATH" {
  mkdir -p "$TEST_TMP/early"; export PATH="$TEST_TMP/early:$PATH"
  fake_tool yq 'yq 3.4.3' "$TEST_TMP/early"
  yq_release amd64
  run deps_install_yq
  [ "$status" -eq 1 ]
  [[ "$output" == *"comes first in PATH"* ]]
}

@test "the snap yq is accepted as it is" {
  fake_tool yq 'yq (https://github.com/mikefarah/yq/) version v4.44.3'
  run deps_ensure yq
  [ "$status" -eq 0 ]
  [[ "$output" == *already\ installed* ]]
}

@test "Docker on Ubuntu uses Docker's install script and enables the service" {
  docker_script
  run deps_ensure docker
  [ "$status" -eq 0 ]
  [[ "$output" == *"docker  installed: Docker version 29.0.0"* ]]
  grep -q 'curl .*https://get.docker.com' "$CALLS"
  grep -q 'systemctl enable --now docker' "$CALLS"
}

@test "Docker on Rocky Linux uses Docker's dnf repository" {
  rm "$STUBS/apt-get"
  os_release rocky 'rhel centos fedora'
  run deps_ensure docker
  [ "$status" -eq 0 ]
  grep -q 'dnf config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo' "$CALLS"
  grep -q 'dnf install -y -q docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin' "$CALLS"
  ! grep -q get.docker.com "$CALLS"
}

@test "Docker on an unknown distribution fails with a link to the docs" {
  os_release alpine ''
  run deps_install_docker
  [ "$status" -eq 1 ]
  [[ "$output" == *"docs.docker.com/engine/install"* ]]
}

@test "a failed Docker script reports the tool as failed" {
  run deps_ensure docker
  [ "$status" -eq 1 ]
  [[ "$output" == *"docker  FAILED"* ]]
}

@test "Caddy on apt adds Caddy's repository, then installs and starts it" {
  caddy_repo
  run deps_ensure caddy
  [ "$status" -eq 0 ]
  [[ "$output" == *"caddy   installed: v2.10.0"* ]]
  grep -q 'cloudsmith' "$OPFORGE_APT_SOURCES/caddy-stable.list"
  [ -s "$OPFORGE_APT_KEYRINGS/caddy-stable-archive-keyring.gpg" ]
  grep -q 'apt-get install -y -q caddy' "$CALLS"
  # The index is refreshed after the repository is added.
  [ "$(grep -c 'apt-get update' "$CALLS")" -eq 2 ]
  grep -q 'systemctl enable --now caddy' "$CALLS"
}

@test "Caddy on dnf uses the official COPR" {
  rm "$STUBS/apt-get"
  run deps_ensure caddy
  [ "$status" -eq 0 ]
  grep -q 'dnf copr enable -y @caddy/caddy' "$CALLS"
}

@test "a service that will not start does not fail the install" {
  caddy_repo
  stub systemctl 'exit 1'
  run deps_ensure caddy
  [ "$status" -eq 0 ]
  [[ "$output" == *"caddy   installed"* ]]
}
