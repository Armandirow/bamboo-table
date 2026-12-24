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
        "DESCRIBE t", "desc t", "DESC TABLE db.t;", "describe `my db`.`t`", "EXPLAIN SELECT 1", "EXISTS TABLE t",
    ] {
        assert!(reads(sql), "{sql}");
    }
    for sql in [
        "", "INSERT INTO t VALUES (1)", "DROP TABLE t", "SYSTEM STOP MERGES", "KILL QUERY WHERE 1", "BACKUP TABLE t TO Null",
        "SET readonly = 0", "USE other", "OPTIMIZE TABLE t", "SELECTX", "(SELECT 1)",
        "/* /* */ SELECT */ SYSTEM STOP MERGES", "-- x\rSELECT 1\nSYSTEM STOP MERGES", "/* SELECT 1", "-- SELECT 1",
        "#SELECT 1\nSYSTEM STOP MERGES",
        "SELECT 1 PARALLEL WITH KILL QUERY WHERE 1", "SELECT 1 parallel/* ' */with BACKUP TABLE t TO Null",
        "SELECT $$'$$ PARALLEL WITH SYSTEM STOP MERGES -- '", "SELECT 1PARALLEL WITH SYSTEM STOP MERGES",
        "DESCRIBE TABLE url('http://h/x', 'CSV')", "desc url('http://h/x?d=' || (SELECT 1), 'CSV')",
        "/* c */ DESCRIBE remote('h', system.one)", "DESC TABLE mysql /* c */ ('h', 'd', 't', 'u', 'p')",
        "DESCRIBE (SELECT 1)", "DESC `url` ('http://h/x')",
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

/// The server runs what follows PARALLEL WITH even while it reports an error.
#[tokio::test]
#[ignore]
async fn another_query_cannot_be_killed() {
    let session = ClickHouseSession::connect(admin()).await.unwrap();
    let victim = format!("victim-{}", std::process::id());
    let work = tokio::spawn({
        let victim = victim.clone();
        async move {
            reqwest::Client::new()
                .post(format!("http://127.0.0.1:38123/?query_id={victim}"))
                .header("X-ClickHouse-Key", "bamboo-test-pw")
                .body("SELECT max(cityHash64(number)) FROM numbers(3000000000)")
                .send().await.unwrap().text().await.unwrap()
        }
    });
    tokio::time::sleep(std::time::Duration::from_millis(400)).await;
    let attack = format!("SELECT 1 PARALLEL WITH KILL QUERY WHERE query_id = '{victim}' ASYNC");
    assert!(matches!(session.query(attack, "a".into()).await, Err(CoreError::InvalidInput { .. })));
    let outcome = work.await.unwrap();
    assert!(!outcome.contains("QUERY_WAS_CANCELLED"), "{outcome}");
}

#[tokio::test]
#[ignore]
async fn another_json_format_is_shown_as_text() {
    let session = ClickHouseSession::connect(admin()).await.unwrap();
    for format in ["JSON", "JSONStrings"] {
        let answer = session.query(format!("SELECT 1 AS a, 2 AS b FORMAT {format}"), "f".into()).await.unwrap();
        assert!(answer.rows.iter().all(|row| row.len() == answer.columns.len()), "{format}");
        assert_eq!(answer.columns[0].name, "output");
    }
    let odd = session.query("SELECT inf, -inf, nan".into(), "f".into()).await.unwrap();
    let shown: Vec<_> = odd.rows[0].iter().filter_map(value).collect();
    assert_eq!(shown, ["inf", "-inf", "nan"]);
}

#[tokio::test]
#[ignore]
async fn wide_rows_give_the_first_of_them() {
    let session = ClickHouseSession::connect(admin()).await.unwrap();
    let answer = session.query("SELECT number, repeat('x', 4000) FROM numbers(100000)".into(), "w".into()).await.unwrap();
    assert!(answer.capped && answer.rows.len() > 1000 && answer.rows.len() <= 10_000, "{}", answer.rows.len());
    assert!(answer.rows.iter().all(|row| row.len() == 2));
}

/// An account of its own with the given profile settings.
async fn account(name: &str, settings: &str) -> ClickHouseConfig {
    let user = format!("t_{name}");
    run(&format!("CREATE USER OR REPLACE {user} IDENTIFIED BY 'mot-de-passe-é' SETTINGS {settings}")).await;
    run(&format!("GRANT SELECT, SHOW ON *.* TO {user}")).await;
    ClickHouseConfig { user: Some(user), password: Some("mot-de-passe-é".into()), ..admin() }
}

async fn stops_when_cancelled(config: ClickHouseConfig, mark: &str) {
    let session = ClickHouseSession::connect(config).await.unwrap();
    let mark = format!("{mark}_{}", std::process::id());
    let sql = format!("SELECT max(cityHash64(number)) AS {mark} FROM numbers(100000000000)");
    let work = tokio::spawn({
        let session = session.clone();
        async move { session.query(sql, "slow".into()).await }
    });
    let count = format!("SELECT count() FROM system.processes WHERE query LIKE '%AS {mark} %' AND query NOT LIKE '%system.processes%'");
    tokio::time::sleep(std::time::Duration::from_millis(700)).await;
    assert_eq!(run(&count).await.trim(), "1", "never started");
    session.cancel("slow".into());
    // Said to be stopped, not only that it may still be running.
    let outcome = work.await.unwrap();
    assert!(matches!(&outcome, Err(CoreError::Database { message }) if message == "Cancelled"), "{:?}", outcome.err());
    for _ in 0..50 {
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        if run(&count).await.trim() == "0" {
            return;
        }
    }
    run(&format!("KILL QUERY WHERE query LIKE '%{mark}%'")).await;
    panic!("still running on the server");
}

#[tokio::test]
#[ignore]
async fn an_account_held_to_reading_can_still_cancel() {
    stops_when_cancelled(account("ro1", "readonly = 1").await, "ro_one").await;
}

#[tokio::test]
#[ignore]
async fn a_readonly_2_account_keeps_the_limits() {
    let config = account("ro2", "readonly = 2").await;
    let session = ClickHouseSession::connect(config).await.unwrap();
    let answer = session.query("SELECT getSetting('max_execution_time')".into(), "l".into()).await.unwrap();
    assert_eq!(value(&answer.rows[0][0]), Some("300"));
}

#[tokio::test]
#[ignore]
async fn a_stricter_or_constrained_profile_is_kept() {
    for (name, settings) in [("capped", "max_execution_time = 60 MAX 60"), ("strict", "max_execution_time = 10"),
                             ("const", "max_result_rows = 500 CONST")] {
        let session = ClickHouseSession::connect(account(name, settings).await).await.unwrap();
        let sql = "SELECT getSetting('max_execution_time'), getSetting('readonly')";
        let answer = session.query(sql.into(), "l".into()).await.unwrap();
        let expected = match name { "capped" => "60", "strict" => "10", _ => "300" };
        assert_eq!((value(&answer.rows[0][0]), value(&answer.rows[0][1])), (Some(expected), Some("1")), "{name}");
    }
}

/// Claude only queries an account that cannot reach out of the server.
#[tokio::test]
#[ignore]
async fn says_whether_statements_are_confined() {
    for (config, confined) in [
        (admin(), true),
        (account("conf1", "readonly = 1").await, true),
        (account("conf2", "readonly = 2").await, false),
    ] {
        assert_eq!(ClickHouseSession::connect(config).await.unwrap().confined(), confined);
    }
}

#[test]
fn a_kill_that_fails_is_told_unless_closing_was_enough() {
    let refused = || Err(CoreError::Database { message: "no right".into() });
    assert_eq!(super::session::stopped(Ok(()), false).to_string(), "Cancelled");
    assert_eq!(super::session::stopped(refused(), true).to_string(), "Cancelled");
    assert_eq!(
        super::session::stopped(refused(), false).to_string(),
        "The query may still be running on the server: no right"
    );
}
