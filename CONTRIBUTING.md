# Contributing

Thanks for considering OpsForge. The project is Bash-first and values safety, predictable behavior and small composable modules.

## Development setup

Install Bash 5+, Gum, jq, yq, Git, ShellCheck and Bats. Clone the repository and run `tests/run.sh`.

## Contribution rules

1. Keep UI code in `ui/` and business orchestration in `modules/`.
2. Keep infrastructure-specific commands in `adapters/` as adapters are implemented.
3. Do not use `eval` or construct shell command strings for execution.
4. Quote variable expansions and use arrays for commands with dynamic arguments.
5. Never log secrets or put credentials in committed YAML.
6. Destructive operations require explicit confirmation and audit records.
7. Add Bats tests for core behavior and adapter behavior where practical.
8. Run ShellCheck and Bats before opening a pull request.
9. Document supported versions, limitations and rollback behavior.

## Pull requests

Include purpose, changes, tests performed, operational risks and documentation updates. Never include real credentials, production hostnames, backup files or private keys.
