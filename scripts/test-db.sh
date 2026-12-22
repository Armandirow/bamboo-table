#!/usr/bin/env bash
# Throwaway servers for the integration tests. Never touches other containers.
#   scripts/test-db.sh up | test | down
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="/opt/homebrew/opt/rustup/bin:$PATH"
net=bambootable-test
db=bambootable-test-mariadb
password=bamboo-test-pw

up() {
    docker network inspect "$net" >/dev/null 2>&1 || docker network create "$net" >/dev/null
    if ! docker inspect "$db" >/dev/null 2>&1; then
        docker run -d --name "$db" --network "$net" -p 127.0.0.1:33306:3306 \
            -e MARIADB_ROOT_PASSWORD="$password" mariadb:10.11.16 >/dev/null
    else
        docker start "$db" >/dev/null
    fi
    # TCP only answers once the real server, not the init one, is up.
    for _ in $(seq 60); do
        docker exec "$db" mariadb --protocol=tcp -h127.0.0.1 -uroot -p"$password" -e 'select 1' >/dev/null 2>&1 && return 0
        sleep 1
    done
    echo "MariaDB did not start" >&2
    return 1
}

case "${1:-}" in
    up) up ;;
    test) up; cd "$root/core" && cargo test "${@:2}" -- --include-ignored --test-threads=4 ;;
    down)
        docker rm -f "$db" >/dev/null 2>&1 || true
        docker network rm "$net" >/dev/null 2>&1 || true
        ;;
    *) echo "usage: $0 up|test|down" >&2; exit 2 ;;
esac
