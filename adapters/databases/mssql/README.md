# SQL Server adapter status

SQL Server native backup/restore is not implemented in v0.1.0. A future adapter should use SQL Server native `BACKUP DATABASE` / `RESTORE DATABASE` semantics, validate logical file names and paths, support `WITH CHECKSUM`, and verify database state after restore. Do not use the generic logical-dump path for SQL Server.
