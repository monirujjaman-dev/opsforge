# Troubleshooting

## Gum not found

Install Charmbracelet Gum using the official project instructions and verify `command -v gum`.

## yq incompatible

OpsForge expects Mike Farah yq v4. The Python `yq` package is a different tool. Verify with `yq --version`.

## Docker permission denied

Check Docker daemon status and user permissions. Membership in the `docker` group grants root-equivalent access. Do not solve this by running all of OpsForge as root.

## Database password missing

Set the environment variable referenced by `password_env` before invoking the operation. Never add the password to the YAML profile.

## Restic repository cannot be opened

Verify `RESTIC_REPOSITORY`, `RESTIC_PASSWORD`, endpoint, bucket, region, access key and secret key. Confirm the provider's S3 API compatibility and permissions. Do not run `restic init` against an existing repository that cannot be opened until its identity has been checked.

## Restore fails

Check native client version compatibility, target database permissions, dump format and available disk space. Restore to a disposable database and inspect native database logs.
