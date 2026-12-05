#!/usr/bin/env bash
# MongoDB Database Tools adapter. Prefer a protected config file for credentials in production.
mongo_adapter_dump() { local host=$1 port=$2 user=$3 db=$4 output=$5 password=$6; mongodump --host "$host" --port "$port" --username "$user" --password "$password" --authenticationDatabase admin --db "$db" --archive="$output" --gzip; }
mongo_adapter_restore_new() { local host=$1 port=$2 user=$3 source_db=$4 target_db=$5 archive=$6 password=$7; mongorestore --host "$host" --port "$port" --username "$user" --password "$password" --authenticationDatabase admin --archive="$archive" --gzip --nsFrom="$source_db.*" --nsTo="$target_db.*"; }
