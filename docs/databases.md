# Installed database servers

**Databases > Installed database servers** finds the database servers already
running on the host and lets you manage them without writing SQL:
PostgreSQL, MySQL, MariaDB, MongoDB and SQL Server, installed natively or
running in Docker.

## What is detected

- **Native servers**: processes listening on TCP (`postgres`, `mysqld`,
  `mariadbd`, `mongod`, `sqlservr`) and their systemd unit, plus installed
  units that are stopped (`postgresql@*.service`, `mysql`, `mariadb`, `mongod`,
  `mssql-server`). Without `ss`, listeners are read from `/proc`.
- **Containers**: any container whose image is postgres, postgis, timescaledb,
  mysql, percona, mariadb, mongo or SQL Server, with its published host port.

Pick a server to open its menu. The header shows where it runs, its port, and
whether it is reachable from other machines.

## Signing in

OpsForge signs in automatically where it can, and asks only when it can't:

| Server | Automatic sign-in |
|---|---|
| Native PostgreSQL | the `postgres` OS user over the local socket (peer authentication, via sudo) |
| Native MySQL/MariaDB | `root` over the socket (auth_socket / unix_socket, via sudo) |
| Containers | the root credentials the official image reads from its environment (`POSTGRES_USER`, `MYSQL_ROOT_PASSWORD`, `MARIADB_ROOT_PASSWORD`, `MONGO_INITDB_ROOT_*`, `MSSQL_SA_PASSWORD`, and their `_FILE` variants), used inside the container so they never leave it |
| Native SQL Server, MongoDB with auth | asks for an admin user and password, or uses a saved connection whose password variable is set |

Passwords are kept in memory for the session only. They are never printed,
logged or passed as command arguments: statements go to the client on its
standard input, and native clients read credentials from a temporary 0600 file
or the environment.

The command-line clients must be installed where the server runs: `psql`,
`mysql`/`mariadb`, `mongosh` or `sqlcmd` on the host for native servers (the
official images already include them).

## Menus

- **Overview**: version, signed-in user, number of databases and sessions.
- **Connections**: active sessions (user, client address, database, state),
  end a session, connection settings (bind address, port, max connections,
  timeouts, connections in use), change max connections, and connection
  details for applications (host, port and a connection string template).
  PostgreSQL and SQL Server need a restart for a new max connections; OpsForge
  offers it. MariaDB keeps the value in OpsForge's option file. For MongoDB,
  "end a session" stops the session's running operation.
- **Public access**: see below.
- **Users**: list, create, change password, grant or revoke access to a
  database, show a user's access, delete. Access levels are *Full control
  (owner)*, *Read and write* and *Read only*, mapped to each engine (database
  owner / `db_owner` / `dbOwner`, and so on). New passwords can be typed twice
  or generated (24 random characters) into
  `~/.config/opsforge/secrets/db-<server>-<user>.password` (mode 0600). After a
  grant, OpsForge offers to save the user as a connection for backups.
- **Databases**: list with sizes, create (and optionally a user for it),
  delete.
- **Start / stop / restart**: the systemd unit or the container.

### Safeguards

- Deleting a database or a user needs its name typed back, and shows the size
  and the number of connected sessions first.
- Administrator and system accounts (`postgres`, `root`, `mysql.sys`,
  `debian-sys-maint`, `sa`, ...) and the account OpsForge is signed in with
  can't be deleted. System databases are not offered for grants or deletion.
- New user and database names must use letters, digits, `_` or `-`. Every
  name is also quoted for its engine.
- Every change is written to the audit log (without passwords).

## Public access

The menu shows one of:

| State | Meaning |
|---|---|
| local only | listens on loopback addresses only |
| restricted | listens on all interfaces, and the firewall allows the port from specific addresses only |
| blocked | listens on all interfaces, but the firewall blocks the port |
| PUBLIC | listens on all interfaces and the firewall is off or allows the port from anywhere |
| not published | a container without a host port: only containers on its Docker network can connect |

**Allow remote connections** (native servers) asks who may connect: one IP
address or subnet (recommended) or anyone. It then:

1. adds the firewall rule (UFW or firewalld, from the Security menu), limited
   to that source when one was given;
2. changes the bind address: `ALTER SYSTEM SET listen_addresses = '*'` plus a
   tagged `host` line in `pg_hba.conf` for PostgreSQL;
   `bind-address = 0.0.0.0` in OpsForge's own option file (`zz-opsforge.cnf`
   in `mariadb.conf.d`, `mysql.conf.d` or `my.cnf.d`) for MySQL/MariaDB;
   `net.bindIp` in `/etc/mongod.conf`; `mssql-conf set network.ipaddress`;
3. restarts the service and checks that it answers and listens where intended.

**Make local only** lists the remote clients connected now, binds to loopback,
restarts, checks, then removes the firewall rules for the port.

If the server does not come back as intended, the previous config files are
restored and the service restarted again. Firewall rules for an SSH port are
never removed. MongoDB is not opened while `security.authorization` is
disabled. When no firewall is on, OpsForge warns that the port will be open to
every address.

**Containers are not changed.** Docker publishes ports with its own iptables
rules, ahead of UFW and firewalld, so a firewall rule does not protect a
published container port. OpsForge shows the port mapping to use instead
(`127.0.0.1:5432:5432` for local only), with the compose file and service
when the container belongs to a Compose project.

## Testing

`tests/unit/db-servers.bats` covers detection, quoting, exposure, firewall and
config changes with stubs. `tests/integration/db-servers.bats` runs the same
functions against real PostgreSQL 16, MySQL 8.4, MariaDB 11, MongoDB 7 and
SQL Server 2022 containers:

```bash
OPSFORGE_IT_DOCKER=1 bats tests/integration/db-servers.bats
OPSFORGE_IT_DOCKER=1 OPSFORGE_IT_ENGINES="postgresql mysql" bats tests/integration/db-servers.bats
```
