# Directory structure

```text
opsforge/
├── opsforge.sh
├── VERSION, LICENSE, README.md, CHANGELOG.md
├── bootstrap/       # install/uninstall/platform checks
├── core/            # shared services and execution
├── ui/              # Gum presentation components
├── modules/         # application workflows
├── adapters/        # infrastructure-specific implementations
├── templates/       # example YAML profiles
├── scripts/         # non-interactive workers
├── tests/           # unit and integration tests
├── docs/            # architecture and operations documentation
└── .github/         # CI workflows
```

Runtime data is kept outside the source tree:

- `~/.config/opsforge`: configuration and profile files.
- `~/.local/share/opsforge`: state, deployment records, operation metadata and cache.
- `~/.local/state/opsforge/log`: logs.

Override locations with `OPFORGE_CONFIG_DIR`, `OPFORGE_DATA_DIR`, and `OPFORGE_LOG_DIR`.
