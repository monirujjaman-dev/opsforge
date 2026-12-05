#!/usr/bin/env bash
docker_compose_up() { local dir=$1 file=$2; (cd "$dir" && docker compose -f "$file" config -q && docker compose -f "$file" up -d --build); }
docker_compose_stop() { local dir=$1 file=$2; (cd "$dir" && docker compose -f "$file" stop); }
