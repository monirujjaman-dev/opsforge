#!/usr/bin/env bats
# opsforge help, update and uninstall, against a fake installation and a
# curl stub that serves a fake GitHub release from a local directory.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  T="$(mktemp -d)"
  export HOME="$T/home" OPFORGE_BIN_DIR="$T/bin" OPFORGE_REPOSITORY="example/opsforge"
  # CI runners set XDG_CONFIG_HOME; the timer tests expect units under $HOME.
  unset OPFORGE_CONFIG_DIR OPFORGE_DATA_DIR OPFORGE_LOG_DIR OPFORGE_CONFIG OPFORGE_ASSUME_YES XDG_CONFIG_HOME
  mkdir -p "$HOME" "$T/bin" "$T/opt" "$T/stub" "$T/release"

  # Installed copy of the current tree (no .git), as install.sh leaves it.
  INSTALL="$T/opt/opsforge"
  mkdir "$INSTALL"
  tar -C "$ROOT" --exclude=.git -cf - . | tar -C "$INSTALL" -xf -
  printf '0.3.3\n' > "$INSTALL/VERSION"
  ln -s "$INSTALL/opsforge.sh" "$T/bin/opsforge"

  make_release v9.9.9 9.9.9
  printf '{"tag_name":"v9.9.9"}\n' > "$T/release/latest.json"

  cat > "$T/stub/curl" <<STUB
#!/usr/bin/env bash
out=''; url=''
while ((\$#)); do case "\$1" in -o) out="\$2"; shift;; --retry) shift;; -*) ;; *) url="\$1";; esac; shift; done
case "\$url" in
  */releases/latest) src="$T/release/latest.json";;
  */releases/download/*) src="$T/release/\${url##*/}";;
  *) exit 22;;
esac
[[ -f "\$src" ]] || exit 22
if [[ -n "\$out" ]]; then cp "\$src" "\$out"; else cat "\$src"; fi
STUB
  chmod +x "$T/stub/curl"
  export PATH="$T/stub:$PATH"
}

teardown() { rm -rf "$T"; }

# make_release TAG VERSION_IN_ARCHIVE
make_release() {
  local tag="$1" version="$2" tree="$T/tree-$1"
  mkdir -p "$tree"
  tar -C "$ROOT" --exclude=.git -cf - . | tar -C "$tree" -xf -
  printf '%s\n' "$version" > "$tree/VERSION"
  printf 'new-release-marker\n' > "$tree/MARKER"
  tar -C "$tree" -czf "$T/release/opsforge-$tag.tar.gz" .
  (cd "$T/release" && sha256sum "opsforge-$tag.tar.gz" >> SHA256SUMS)
}

opsforge() { bash "$INSTALL/opsforge.sh" "$@"; }

@test "help lists update, uninstall and help" {
  run opsforge help
  [ "$status" -eq 0 ]
  [[ "$output" == *"update "* && "$output" == *"uninstall "* && "$output" == *"help [COMMAND]"* ]]
}

@test "--help still shows the overview" {
  run opsforge --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Commands:"* ]]
}

@test "per-command help works both ways" {
  run opsforge help update
  [ "$status" -eq 0 ]; [[ "$output" == "Usage: opsforge update"* ]]
  run opsforge uninstall --help
  [ "$status" -eq 0 ]; [[ "$output" == "Usage: opsforge uninstall"* ]]
  run opsforge backup --help
  [ "$status" -eq 0 ]; [[ "$output" == *"backup run NAME"* ]]
}

@test "help for an unknown command fails" {
  run opsforge help nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"Unknown command: nope"* ]]
}

@test "update --check reports a newer release without changing anything" {
  run opsforge update --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"0.3.3 -> 9.9.9"* ]]
  [ "$(cat "$INSTALL/VERSION")" = "0.3.3" ]
}

@test "update installs the latest verified release in place" {
  mkdir -p "$HOME/.config/opsforge"; printf 'keep\n' > "$HOME/.config/opsforge/marker"
  run opsforge update --yes
  [ "$status" -eq 0 ]
  [ "$(cat "$INSTALL/VERSION")" = "9.9.9" ]
  [ -f "$INSTALL/MARKER" ]
  [ -x "$INSTALL/opsforge.sh" ]
  [ "$(readlink -f "$T/bin/opsforge")" = "$INSTALL/opsforge.sh" ]
  [ "$(cat "$HOME/.config/opsforge/marker")" = keep ]
  # No staging or previous copies are left next to the install.
  [ "$(ls -A "$T/opt")" = opsforge ]
  run bash "$T/bin/opsforge" --version
  [ "$output" = "OpsForge 9.9.9" ]
}

@test "update says up to date when already on the latest release" {
  printf '9.9.9\n' > "$INSTALL/VERSION"
  run opsforge update --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"up to date"* ]]
  [ ! -f "$INSTALL/MARKER" ]
}

@test "update refuses an archive whose checksum does not match" {
  printf '%064d  opsforge-v9.9.9.tar.gz\n' 0 > "$T/release/SHA256SUMS"
  run opsforge update --yes
  [ "$status" -ne 0 ]
  [[ "$output" == *"Checksum mismatch"* ]]
  [ "$(cat "$INSTALL/VERSION")" = "0.3.3" ]
}

@test "update refuses a release without a checksum entry" {
  : > "$T/release/SHA256SUMS"
  run opsforge update --yes
  [ "$status" -ne 0 ]
  [[ "$output" == *"Checksum entry"* ]]
  [ "$(cat "$INSTALL/VERSION")" = "0.3.3" ]
}

@test "update refuses an archive whose VERSION does not match the tag" {
  rm "$T/release/SHA256SUMS"
  make_release v9.9.9 9.9.8
  run opsforge update --yes
  [ "$status" -ne 0 ]
  [[ "$output" == *"does not match the release tag"* ]]
  [ "$(cat "$INSTALL/VERSION")" = "0.3.3" ]
}

@test "update --version installs a pinned release" {
  make_release v1.0.0 1.0.0
  run opsforge update --version 1.0.0 --yes
  [ "$status" -eq 0 ]
  [ "$(cat "$INSTALL/VERSION")" = "1.0.0" ]
}

@test "update refuses a Git checkout" {
  mkdir "$INSTALL/.git"
  run opsforge update --yes
  [ "$status" -ne 0 ]
  [[ "$output" == *"Git checkout"* ]]
  [ "$(cat "$INSTALL/VERSION")" = "0.3.3" ]
}

@test "update without a terminal and without --yes changes nothing" {
  run opsforge update < /dev/null
  [ "$status" -ne 0 ]
  [[ "$output" == *"--yes"* ]]
  [ "$(cat "$INSTALL/VERSION")" = "0.3.3" ]
}

@test "update rejects unknown options" {
  run opsforge update --bogus
  [ "$status" -eq 2 ]
}

@test "uninstall removes launcher and program but keeps data by default" {
  run opsforge uninstall --yes
  [ "$status" -eq 0 ]
  [ ! -e "$T/bin/opsforge" ]
  [ ! -e "$INSTALL" ]
  [ -d "$HOME/.config/opsforge" ]
  [ -d "$HOME/.local/share/opsforge" ]
}

@test "uninstall --purge also removes config, data, logs and backup timers" {
  units="$HOME/.config/systemd/user"; mkdir -p "$units"
  touch "$units/opsforge-backup-db.timer" "$units/opsforge-backup-db.service" "$units/other.timer"
  run opsforge uninstall --purge --yes
  [ "$status" -eq 0 ]
  [ ! -e "$INSTALL" ]
  [ ! -e "$HOME/.config/opsforge" ]
  [ ! -e "$HOME/.local/share/opsforge" ]
  [ ! -e "$HOME/.local/state/opsforge/log" ]
  [ ! -e "$units/opsforge-backup-db.timer" ]
  [ -e "$units/other.timer" ]
}

@test "uninstall keeps the code of a Git checkout" {
  mkdir "$INSTALL/.git"
  run opsforge uninstall --yes
  [ "$status" -eq 0 ]
  [ ! -e "$T/bin/opsforge" ]
  [ -f "$INSTALL/opsforge.sh" ]
}

@test "uninstall without a terminal and without --yes changes nothing" {
  run opsforge uninstall < /dev/null
  [ "$status" -ne 0 ]
  [ -e "$T/bin/opsforge" ]
  [ -d "$INSTALL" ]
}

@test "purge refuses to delete a directory as broad as HOME" {
  export OPFORGE_DATA_DIR="$HOME"
  touch "$HOME/precious"
  run opsforge uninstall --purge --yes
  [ -f "$HOME/precious" ]
  [[ "$output" == *"too broad"* ]]
}

@test "version comparison orders releases numerically" {
  source "$ROOT/modules/self/self.sh"
  opsforge_self_version_gt 0.10.0 0.9.9
  ! opsforge_self_version_gt 0.3.3 0.3.3
  ! opsforge_self_version_gt 0.3.2 0.3.10
}
