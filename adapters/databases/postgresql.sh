#!/usr/bin/env bash
# PostgreSQL native logical backup adapter.
pg_adapter_dump() { local host=$1 port=$2 user=$3 db=$4 output=$5 password=$6; PGPASSWORD="$password" pg_dump -h "$host" -p "$port" -U "$user" -d "$db" -Fc -f "$output"; }
pg_adapter_restore_new() { local host=$1 port=$2 user=$3 target=$4 archive=$5 password=$6; PGPASSWORD="$password" createdb -h "$host" -p "$port" -U "$user" "$target" && PGPASSWORD="$password" pg_restore --no-owner -h "$host" -p "$port" -U "$user" -d "$target" "$archive"; }
