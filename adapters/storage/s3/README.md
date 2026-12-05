# S3-compatible storage adapter

OpsForge v0.1.0 uses Restic's native S3 backend. The storage profile stores endpoint, bucket, repository prefix and environment-variable names for access credentials. Provider-specific compatibility, region, path-style behavior and IAM permissions must be verified with `restic snapshots` before production use.
