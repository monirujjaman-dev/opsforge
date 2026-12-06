# Integration tests

Integration tests must run against disposable containers and never production databases.
Recommended services: PostgreSQL, MySQL, MongoDB and MinIO. Add tests for dump, upload,
snapshot discovery, restore-to-new-database, checksum verification and failure cleanup.
SQL Server must be tested separately with the official SQL Server Linux container and
matching command-line tooling. Mount the backup directory into the container at the same path as on the host so `BACKUP DATABASE` and `RESTORE DATABASE` see the same files.
