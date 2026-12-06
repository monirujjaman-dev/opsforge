#!/usr/bin/env bash
# `opsforge help [COMMAND]` and `opsforge COMMAND --help`.
# To document a new command, add a topic to opsforge_help_topic and a line to
# the command list in opsforge_help_overview.

opsforge_help_overview() {
  cat <<'HELP'
OpsForge - Linux infrastructure management CLI

Usage:
  opsforge                     Start the interactive console
  opsforge COMMAND [OPTIONS]   Run a command without the console

Commands:
  help [COMMAND]       Show this help, or detailed help for one command
  update               Update OpsForge to the latest GitHub release
  uninstall            Remove OpsForge from this machine
  backup run NAME      Run a configured backup profile (non-interactive)
  backup catalog       Show the local backup catalog
  runtime ...          Manage .NET and Node.js versions for systemd apps

Options:
  --check              Inspect runtime dependencies and paths
  --version, -v        Show the installed version
  --help, -h           Show this help

Run 'opsforge help COMMAND' or 'opsforge COMMAND --help' for details.

Configuration can be overridden with OPFORGE_CONFIG_DIR, OPFORGE_DATA_DIR,
OPFORGE_LOG_DIR and OPFORGE_CONFIG environment variables.
HELP
}

# Print help for one topic; return 1 for an unknown topic.
opsforge_help_topic() {
  case "$1" in
    help) cat <<'HELP'
Usage: opsforge help [COMMAND]

Show the list of commands, or detailed help for COMMAND.
The same help is in the console under OpsForge > Help.
HELP
    ;;
    update) cat <<'HELP'
Usage: opsforge update [--check] [--version TAG] [--force] [--yes]

Download a GitHub release of OpsForge and replace this installation in place.
The archive is verified against the release's SHA256SUMS and its VERSION file
must match the tag, the same checks the installer makes. The previous version
is restored if the replacement fails. Configuration, data and logs are not
touched. Installations owned by root (the curl | sudo bash installer) are
replaced through sudo; run the command as your normal user.

Options:
  --check          Only report whether a newer release exists
  --version TAG    Install this release (for example v0.3.3), including older ones
  --force          Reinstall even when already on that version
  --yes, -y        Do not ask for confirmation

Environment:
  OPFORGE_REPOSITORY   Release repository (default monirujjaman-dev/opsforge)

A Git checkout is not replaced; update it with 'git pull --ff-only'.
HELP
    ;;
    uninstall) cat <<'HELP'
Usage: opsforge uninstall [--keep-data | --purge] [--yes]

Remove the opsforge launcher and the program directory. Steps that need root
(for example /opt/opsforge and /usr/local/bin/opsforge) run through sudo; run
the command as the user whose configuration you want to keep or remove, not
with sudo. A Git checkout's code is kept; only its launcher is removed.

Without an option the console asks whether to keep configuration, data and
logs; without a terminal they are kept.

Options:
  --keep-data   Keep configuration, data and logs (default)
  --purge       Also delete configuration, data, logs and OpsForge backup
                timers (systemd user units). Remote backups in your storage
                provider and running applications are never touched.
  --yes, -y     Do not ask for confirmation
HELP
    ;;
    backup) cat <<'HELP'
Usage:
  opsforge backup run NAME   Run backup profile NAME without the console
  opsforge backup catalog    Show the local backup catalog

Backup profiles live in $OPFORGE_CONFIG_DIR/backups/NAME.yml. Create them and
install schedules from the console under Backup & restore and Scheduler.
See docs/backup-and-restore.md.
HELP
    ;;
    runtime) cat <<'HELP'
Usage:
  opsforge runtime list
  opsforge runtime install node [lts|latest|22|22.11.0]
  opsforge runtime install dotnet [8.0|9.0|LTS|STS|VERSION] [sdk|aspnetcore|dotnet]
  opsforge runtime remove node VERSION
  opsforge runtime remove dotnet sdk|Microsoft.NETCore.App|Microsoft.AspNetCore.App VERSION
  opsforge runtime default node VERSION
  opsforge runtime pin-sdk DIRECTORY VERSION
  opsforge runtime use APP node VERSION | APP dotnet CHANNEL
  opsforge runtime unuse APP

Node.js versions are installed side by side in /opt/nodejs, .NET SDKs and
runtimes in /opt/dotnet. 'use' makes a systemd app run on that runtime through
a drop-in unit file. The same actions are in the console under Runtimes.
See docs/runtimes.md.
HELP
    ;;
    check|--check) cat <<'HELP'
Usage: opsforge --check

Show the OpsForge version, operating system, which required and optional
tools are installed, and the configuration, data and log directories.
HELP
    ;;
    version|--version|-v) cat <<'HELP'
Usage: opsforge --version

Show the installed OpsForge version.
HELP
    ;;
    *) return 1;;
  esac
}

opsforge_help() {
  local topic="${1:-}"
  if [[ -z "$topic" ]]; then opsforge_help_overview; return 0; fi
  opsforge_help_topic "$topic" && return 0
  printf "Unknown command: %s. Run 'opsforge help' for the list of commands.\n" "$topic" >&2
  return 2
}
