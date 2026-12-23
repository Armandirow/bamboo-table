//! Against the throwaway server of `scripts/test-db.sh`, mostly as an account that may do anything:
//! whatever does not change there is the app's doing.

use super::*;
use crate::CoreError;
use crate::mariadb::Cell;
use crate::tunnel::TunnelConfig;

fn admin() -> ClickHouseConfig {
    ClickHouseConfig {
        host: "127.0.0.1".into(),
        port: 38123,
        user: None,
        password: Some("bamboo-test-pw".into()),
        database: None,
        tls: false,
        tunnel: None,
    }
}

async fn run(sql: &str) -> String {
    let answer = reqwest::Client::new()
        .post("http://127.0.0.1:38123/")
        .header("X-ClickHouse-Key", "bamboo-test-pw")
        .body(sql.to_string())
        .send()
        .await
        .expect("scripts/test-db.sh up");
    answer.text().await.unwrap()
}

async fn seeded(name: &str) -> (String, std::sync::Arc<ClickHouseSession>) {
    let table = format!("t_{name}_{}", std::process::id());
    run(&format!("DROP TABLE IF EXISTS {table}")).await;
    run(&format!(
        "CREATE TABLE {table} (id UInt64, at DateTime, note Nullable(String), price Decimal(20, 4)) \
         ENGINE = MergeTree ORDER BY id"
    ))
    .await;
    run(&format!(
        "INSERT INTO {table} VALUES (9007199254740993, '2026-01-02 03:04:05', NULL, 1.5), (2, now(), 'b', 2)"
    ))
    .await;
    (table, ClickHouseSession::connect(admin()).await.unwrap())
}

fn value(cell: &Cell) -> Option<&str> {
    match cell {
        Cell::Text { value, .. } => Some(value),
        _ => None,
    }
}

#[test]
fn only_statements_that_read_pass() {
    for sql in [
        "SELECT 1", "  select 1", "\n-- why\nSELECT 1", "# note\nshow tables", "/* a /* b */ c */ WITH 1 AS x SELECT x",
        "DESCRIBE t", "desc t", "EXPLAIN SELECT 1", "EXISTS TABLE t",
    ] {
        assert!(reads(sql), "{sql}");
    }
    for sql in [
        "", "INSERT INTO t VALUES (1)", "DROP TABLE t", "SYSTEM STOP MERGES", "KILL QUERY WHERE 1", "BACKUP TABLE t TO Null",
        "SET readonly = 0", "USE other", "OPTIMIZE TABLE t", "SELECTX", "(SELECT 1)",
        "/* /* */ SELECT */ SYSTEM STOP MERGES", "-- x\rSELECT 1\nSYSTEM STOP MERGES", "/* SELECT 1", "-- SELECT 1",
        "#SELECT 1\nSYSTEM STOP MERGES",
    ] {
        assert!(!reads(sql), "{sql}");
    }
}

#[tokio::test]
#[ignore]
async fn connects_and_refuses_a_wrong_password() {
    let session = ClickHouseSession::connect(admin()).await.unwrap();
    assert!(!session.version().is_empty());
    let wrong = ClickHouseConfig { password: Some("nope".into()), ..admin() };
    assert!(matches!(ClickHouseSession::connect(wrong).await, Err(CoreError::Auth { .. })));
}

#[tokio::test]
#[ignore]
async fn an_account_already_held_to_reading_works() {
    let config = ClickHouseConfig { user: Some("reader".into()), password: Some("reader-pw".into()), ..admin() };
    let session = ClickHouseSession::connect(config).await.unwrap();
    let answer = session.query("SELECT 1".into(), "r".into()).await.unwrap();
    assert_eq!(value(&answer.rows[0][0]), Some("1"));
}

#[tokio::test]
#[ignore]
async fn lists_tables_and_columns() {
    let (table, session) = seeded("list").await;
    let tables = session.tables().await.unwrap();
    let mine = tables.iter().find(|t| t.name == table).unwrap();
    assert_eq!((mine.database.as_str(), mine.engine.as_str(), mine.rows), ("default", "MergeTree", Some(2)));
    assert!(mine.bytes.unwrap() > 0);
    let columns = session.columns("default".into(), table.clone()).await.unwrap();
    let shown: Vec<(&str, &str, bool)> = columns.iter().map(|c| (c.name.as_str(), c.kind.as_str(), c.key)).collect();
    assert_eq!(shown[0], ("id", "UInt64", true));
    assert_eq!(shown[2], ("note", "Nullable(String)", false));
    run(&format!("DROP TABLE {table}")).await;
}

#[tokio::test]
#[ignore]
async fn reads_rows_with_values_as_stored() {
    let (table, session) = seeded("read").await;
    let answer = session.query(format!("SELECT * FROM {table} ORDER BY id DESC"), "q".into()).await.unwrap();
    assert_eq!(answer.columns[0].type_name, "UInt64");
    assert_eq!(value(&answer.rows[0][0]), Some("9007199254740993"));
    assert_eq!(answer.rows[0][2], Cell::Null);
    assert_eq!(value(&answer.rows[0][3]), Some("1.5"));
    assert_eq!((answer.rows.len(), answer.rows_read, answer.capped), (2, 2, false));

    let many = session.query("SELECT number FROM numbers(50000)".into(), "q".into()).await.unwrap();
    assert_eq!((many.rows.len(), many.capped), (10_000, true));
    let csv = session.query("SELECT 1, 'a' FORMAT CSV".into(), "q".into()).await.unwrap();
    assert_eq!((csv.columns[0].name.as_str(), value(&csv.rows[0][0])), ("output", Some("1,\"a\"")));
    let bad = session.query("SELECT nope".into(), "q".into()).await;
    assert!(matches!(&bad, Err(CoreError::Database { message }) if message.contains("nope")), "{:?}", bad.err());
    run(&format!("DROP TABLE {table}")).await;
}

#[tokio::test]
#[ignore]
async fn nothing_typed_can_write() {
    let (table, session) = seeded("write").await;
    for sql in [
        format!("INSERT INTO {table} (id) VALUES (3)"),
        format!("DROP TABLE {table}"),
        format!("SELECT 1; DROP TABLE {table}"),
        format!("/* /* */ SELECT */ TRUNCATE TABLE {table}"),
        format!("WITH 3 AS x INSERT INTO {table} (id) SELECT x"),
        "SELECT 1 SETTINGS readonly = 0".into(),
        "SELECT * FROM url('http://127.0.0.1:8123/ping', 'LineAsString')".into(),
        "SELECT 1 PARALLEL WITH SYSTEM STOP MERGES".into(),
    ] {
        assert!(session.query(sql.clone(), "w".into()).await.is_err(), "{sql}");
    }
    assert_eq!(run(&format!("SELECT count() FROM {table}")).await.trim(), "2");
    run(&format!("DROP TABLE {table}")).await;
}

#[tokio::test]
#[ignore]
async fn cancel_stops_the_work_on_the_server() {
    let session = ClickHouseSession::connect(admin()).await.unwrap();
    let mark = format!("cancel_mark_{}", std::process::id());
    let sql = format!("SELECT max(cityHash64(number)) AS {mark} FROM numbers(100000000000)");
    let work = tokio::spawn({
        let session = session.clone();
        async move { session.query(sql, "slow".into()).await }
    });
    let count = format!("SELECT count() FROM system.processes WHERE query LIKE '%AS {mark} %' AND query NOT LIKE '%system.processes%'");
    let mut running = false;
    for _ in 0..50 {
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        running = run(&count).await.trim() == "1";
        if running {
            break;
        }
    }
    assert!(running, "never started");
    session.cancel("slow".into());
    assert!(matches!(work.await.unwrap(), Err(CoreError::Database { message }) if message == "Cancelled"));
    for _ in 0..80 {
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        if run(&count).await.trim() == "0" {
            return;
        }
    }
    panic!("still running on the server");
}

#[tokio::test]
#[ignore]
async fn connects_through_the_tunnel() {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/target/test-ssh");
    let copy = format!("{dir}/config-ch-{}", std::process::id());
    std::fs::copy(format!("{dir}/config"), &copy).expect("scripts/test-db.sh up");
    let tunnel = TunnelConfig { host: "testssh".into(), user: None, port: None, config_file: Some(copy) };
    let config =
        ClickHouseConfig { host: "bambootable-test-clickhouse".into(), port: 8123, tunnel: Some(tunnel), ..admin() };
    ClickHouseSession::connect(config).await.unwrap().tables().await.unwrap();
}
