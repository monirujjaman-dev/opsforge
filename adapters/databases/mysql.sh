#!/usr/bin/env bash
# MySQL/MariaDB logical backup adapter.
mysql_adapter_dump() { local host=$1 port=$2 user=$3 db=$4 output=$5 password=$6; MYSQL_PWD="$password" mysqldump --single-transaction --routines --triggers -h "$host" -P "$port" -u "$user" "$db" > "$output"; }
mysql_adapter_restore_new() { local host=$1 port=$2 user=$3 target=$4 archive=$5 password=$6; MYSQL_PWD="$password" mysqladmin -h "$host" -P "$port" -u "$user" create "$target" && MYSQL_PWD="$password" mysql -h "$host" -P "$port" -u "$user" "$target" < "$archive"; }
