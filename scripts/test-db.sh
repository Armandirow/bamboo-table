#!/usr/bin/env bash
# Throwaway servers for the integration tests. Never touches other containers.
#   scripts/test-db.sh up | test | down
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="/opt/homebrew/opt/rustup/bin:$PATH"
net=bambootable-test
db=bambootable-test-mariadb
password=bamboo-test-pw
ssh=bambootable-test-sshd
redis=bambootable-test-redis
es=bambootable-test-es
ch=bambootable-test-clickhouse
keys="$root/core/target/test-ssh"

up_ssh() {
    mkdir -p "$keys"
    [ -f "$keys/id" ] || ssh-keygen -q -t ed25519 -N '' -f "$keys/id"
    cat > "$keys/config" <<CONFIG
Host testssh
    HostName 127.0.0.1
    Port 32222
    User tunnel
    IdentityFile "$keys/id"
    IdentitiesOnly yes
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
CONFIG
    if ! docker inspect "$ssh" >/dev/null 2>&1; then
        docker build -q -t bambootable-test-sshd "$root/core/tests/sshd" >/dev/null
        docker run -d --name "$ssh" --network "$net" -p 127.0.0.1:32222:22 bambootable-test-sshd >/dev/null
    else
        docker start "$ssh" >/dev/null
    fi
    docker exec -i "$ssh" sh -c 'cat > /home/tunnel/.ssh/authorized_keys && chown -R tunnel /home/tunnel/.ssh' < "$keys/id.pub"
}

up_redis() {
    if ! docker inspect "$redis" >/dev/null 2>&1; then
        docker run -d --name "$redis" --network "$net" -p 127.0.0.1:36379:6379 redis:7.4 \
            redis-server --requirepass "$password" >/dev/null
    else
        docker start "$redis" >/dev/null
    fi
    for _ in $(seq 30); do
        [ "$(rcli ping 2>/dev/null)" = PONG ] && break
        sleep 1
    done
    # Allowed exactly what the app may send, so a test fails if it sends anything else.
    rcli ACL SETUSER reader reset on '>reader-pw' '~*' '-@all' \
        +auth +select '+client|setinfo' +ping +scan +type +pttl +strlen +getrange +hlen +hstrlen +hget +hscan \
        +exists +llen +lindex +lrange +scard +sscan +zcard +zscore +zrange +zrevrange +xlen +xrevrange >/dev/null
    seed_queues
}

# Database 1 holds queues written by the real Bull and BullMQ.
seed_queues() {
    docker build -q -t bambootable-test-bullseed "$root/core/tests/bullseed" >/dev/null
    rcli -n 1 flushdb >/dev/null
    docker run --rm --network "$net" bambootable-test-bullseed
}

# The version the user runs. A reader role that cannot write backs up the app's own list.
up_es() {
    if ! docker inspect "$es" >/dev/null 2>&1; then
        docker run -d --name "$es" --network "$net" -p 127.0.0.1:39200:9200 \
            -e discovery.type=single-node -e xpack.security.enabled=true -e xpack.security.authc.api_key.enabled=true -e ELASTIC_PASSWORD="$password" \
            -e ES_JAVA_OPTS='-Xms512m -Xmx512m' docker.elastic.co/elasticsearch/elasticsearch:7.17.23 >/dev/null
    else
        docker start "$es" >/dev/null
    fi
    for _ in $(seq 90); do
        ecurl '_cluster/health?wait_for_status=yellow&timeout=1s' -f >/dev/null 2>&1 && break
        sleep 1
    done
    ecurl '_security/role/bamboo_reader' -f -X PUT -d '{"cluster":["monitor"],
        "indices":[{"names":["*"],"privileges":["read","monitor","view_index_metadata"]}]}' >/dev/null
    ecurl '_security/user/reader' -f -X PUT -d '{"password":"reader-pw","roles":["bamboo_reader"]}' >/dev/null
}

# `reader` may only read by profile (readonly=1); `default` may do anything, to prove the app cannot.
up_ch() {
    if ! docker inspect "$ch" >/dev/null 2>&1; then
        docker run -d --name "$ch" --network "$net" -p 127.0.0.1:38123:8123 --ulimit nofile=262144:262144 \
            -e CLICKHOUSE_PASSWORD="$password" -e CLICKHOUSE_DEFAULT_ACCESS_MANAGEMENT=1 clickhouse:lts >/dev/null
    else
        docker start "$ch" >/dev/null
    fi
    for _ in $(seq 60); do
        chq 'SELECT 1' >/dev/null 2>&1 && break
        sleep 1
    done
    chq "CREATE USER IF NOT EXISTS reader IDENTIFIED BY 'reader-pw' SETTINGS readonly = 1"
    chq 'GRANT SELECT, SHOW ON *.* TO reader'
}

chq() {
    curl -sf "http://127.0.0.1:38123/" -H "X-ClickHouse-User: default" -H "X-ClickHouse-Key: $password" \
        --data-binary "$1"
}

ecurl() {
    curl -s -u "elastic:$password" -H 'Content-Type: application/json' "http://127.0.0.1:39200/$1" "${@:2}"
}

rcli() {
    docker exec -e REDISCLI_AUTH="$password" "$redis" redis-cli "$@"
}

up() {
    docker network inspect "$net" >/dev/null 2>&1 || docker network create "$net" >/dev/null
    if ! docker inspect "$db" >/dev/null 2>&1; then
        docker run -d --name "$db" --network "$net" -p 127.0.0.1:33306:3306 \
            -e MARIADB_ROOT_PASSWORD="$password" mariadb:10.11.16 >/dev/null
    else
        docker start "$db" >/dev/null
    fi
    up_ssh
    up_redis
    up_es
    up_ch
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
        docker rm -f "$db" "$ssh" "$redis" "$es" "$ch" >/dev/null 2>&1 || true
        docker network rm "$net" >/dev/null 2>&1 || true
        ;;
    *) echo "usage: $0 up|test|down" >&2; exit 2 ;;
esac
