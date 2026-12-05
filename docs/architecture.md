# Architecture

## Overview

OpsForge is a local-first, single-server orchestration CLI. Bash is the primary control plane; external tools perform specialized operations. The architecture separates presentation, workflows, core services and infrastructure adapters.

```text
Gum UI
  -> Module controller
    -> Core services (config, executor, logger, audit, lock, state)
      -> Infrastructure adapters / native tools
        -> Linux, Docker, Git, database engines, Restic/S3
```

## Layer responsibilities

- `ui/`: terminal presentation only; no infrastructure business logic.
- `modules/`: user workflows and business orchestration.
- `core/`: shared configuration, execution, logging, security, state and locking.
- `adapters/`: engine/provider-specific integrations.
- `scripts/`: non-interactive worker entry points.
- `bootstrap/`: installation and platform checks.

## Execution rules

Commands must be invoked as Bash arrays, never through `eval`. User-controlled values must be validated and quoted. Privileged commands use `sudo` only at the operation boundary. Long-running operations should record status and support locking. Secrets must be redacted and must not be persisted in ordinary YAML.

## Persistence

Configuration is YAML, operation metadata is JSON, logs are text/JSONL, and locks are filesystem-based. Writes should be atomic. The initial release does not require a database server or daemon.

## Extension model

New database, hosting, backup or storage integrations should implement a narrow adapter contract: dependency check, configuration validation, operation, result and error reporting, and tests. Modules must not hard-code provider-specific behavior in UI functions.

## Future multi-server direction

The current release executes locally. A future remote execution adapter may invoke a constrained remote agent over SSH. Do not assume remote management is available in v0.1.0.
