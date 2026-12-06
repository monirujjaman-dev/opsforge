# .NET and Node.js runtimes

OpsForge installs several .NET and Node.js versions side by side and lets each
app hosted with systemd pick one. Containers bring their own runtime, so this
applies to systemd apps only.

Open **Runtimes** in the main menu, or use the command line:

```bash
opsforge runtime list
opsforge runtime install node lts          # or latest, 22, 22.11.0
opsforge runtime default node 22.12.0
opsforge runtime remove node 20.18.1
opsforge runtime install dotnet 8.0 aspnetcore   # sdk | aspnetcore | dotnet
opsforge runtime install dotnet 9.0              # SDK by default
opsforge runtime remove dotnet sdk 9.0.100
opsforge runtime pin-sdk /opt/apps/api 8.0.404   # writes global.json
opsforge runtime use api node 22.12.0
opsforge runtime use api dotnet 8.0
opsforge runtime unuse api
```

Installing and removing needs root (OpsForge uses `sudo` when not root).

## Node.js

Node.js comes from the official release tarballs on nodejs.org, checked
against the release's `SHASUMS256.txt`, and unpacked to
`/opt/nodejs/v<version>`. `/opt/nodejs/current` points to the default, and
`node`, `npm`, `npx` and `corepack` in `/usr/local/bin` follow it.

Why not nvm or NodeSource? nvm installs per user and needs a shell to load it,
which systemd units do not have. NodeSource's apt repository holds one Node.js
version per machine. Tarballs give every version a fixed path that a unit can
use and need no shell setup.

A version that is the default or that an app uses cannot be removed.

## .NET

.NET is installed with Microsoft's `dotnet-install.sh` into one shared root,
`/opt/dotnet`, where SDKs and runtimes sit side by side. `/usr/local/bin/dotnet`
links to it, and `/etc/dotnet/install_location` points app executables
(`./MyApp`) at it. Do not mix this with the `dotnet-*` OS packages; OpsForge
warns when it finds them.

.NET has no single default: `dotnet` uses the newest SDK unless a `global.json`
pins one (`pin-sdk`), and an app runs on the newest installed patch of the
.NET version it was built for. So apps pick a channel such as `8.0`, and
OpsForge checks that a runtime of that channel is installed. The last runtime
of a channel that an app uses cannot be removed.

## How a systemd app gets its runtime

`opsforge runtime use APP ...` writes
`/etc/systemd/system/<service>.service.d/opsforge-runtime.conf`, records the
choice under `runtime:` in the app profile and reloads systemd. The drop-in
puts the runtime first on `PATH` (and sets `DOTNET_ROOT` for .NET). On systemd
250 or later it also sets `ExecSearchPath=`, so `ExecStart=node server.js` or
`ExecStart=dotnet MyApp.dll` resolves to the chosen version. On older systemd,
use `ExecStart=/usr/bin/env node server.js`. An absolute path such as
`/usr/bin/node` in the unit is not changed. Restart the app to apply.

Paths can be changed with `OPFORGE_NODE_ROOT`, `OPFORGE_DOTNET_ROOT`,
`OPFORGE_RUNTIME_BIN_DIR` and `OPFORGE_SYSTEMD_DIR`. Set `OPFORGE_RUNTIME_SUDO=0`
when those paths belong to your user and no `sudo` is needed.
