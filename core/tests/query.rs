mod common;

use std::sync::Arc;
use std::time::{Duration, Instant};

use bamboo_core::CoreError;
use bamboo_core::mariadb::{Access, Cell, MariaSession, ResultSet, Sort};

async fn fixture() -> (Arc<MariaSession>, String) {
    let db = common::unique_db();
    common::execute(&[
        &format!("DROP DATABASE IF EXISTS {db}"),
        &format!("CREATE DATABASE {db}"),
        &format!("CREATE TABLE {db}.t (id INT PRIMARY KEY, name VARCHAR(50), d DECIMAL(10,2), at DATETIME(6), f FLOAT, big BIGINT UNSIGNED, j JSON, e ENUM('a','b'), l VARCHAR(20) CHARACTER SET latin1, b BLOB, long_text MEDIUMTEXT)"),
        &format!("INSERT INTO {db}.t VALUES (1, NULL, 12.50, '2026-01-02 03:04:05.000006', 1.5, 18446744073709551615, '{{\"a\":1}}', 'b', 'café', X'00FF10', REPEAT('x', 20000))"),
        &format!("INSERT INTO {db}.t (id, name) VALUES (2, ''), (3, 'zed')"),
    ])
    .await;
    (common::session().await, db)
}

async fn run(session: &MariaSession, sql: &str) -> Arc<ResultSet> {
    session.run(sql.into(), Access::ReadWrite).await.unwrap_or_else(|e| panic!("{sql}: {e}"))
}

fn text(value: &str) -> Cell {
    Cell::Text { value: value.into(), truncated: false }
}

#[tokio::test]
#[ignore]
async fn null_and_empty_differ_and_types_render_as_server_text() {
    let (s, db) = fixture().await;
    let r = run(&s, &format!("SELECT name, d, at, f, big, j, e, l, b FROM {db}.t ORDER BY id")).await;
    let rows = r.rows(0, 10);
    assert_eq!(rows[0][0], Cell::Null);
    assert_eq!(rows[1][0], text(""));
    assert_eq!(rows[0][1..8], [
        text("12.50"), text("2026-01-02 03:04:05.000006"), text("1.5"),
        text("18446744073709551615"), text("{\"a\":1}"), text("b"), text("café"),
    ]);
    assert_eq!(rows[0][8], Cell::Binary { bytes: 3 });
}

#[tokio::test]
#[ignore]
async fn long_text_is_truncated() {
    let (s, db) = fixture().await;
    let r = run(&s, &format!("SELECT long_text FROM {db}.t WHERE id = 1")).await;
    match &r.rows(0, 1)[0][0] {
        Cell::Text { value, truncated } => assert!(*truncated && value.chars().count() == 10_000),
        other => panic!("{other:?}"),
    }
}

#[tokio::test]
#[ignore]
async fn result_is_capped() {
    let (s, db) = fixture().await;
    let r = run(&s, &format!("SELECT seq FROM {db}.seq_1_to_10001")).await;
    assert_eq!((r.row_count(), r.capped()), (10_000, true));
    assert_eq!(r.rows(9_999, 10).len(), 1);
    assert!(r.rows(20_000, 10).is_empty());
    assert!(!run(&s, "SELECT 1").await.capped(), "the rest was drained");
}

#[tokio::test]
#[ignore]
async fn source_columns_are_reported() {
    let (s, db) = fixture().await;
    let r = run(&s, &format!("SELECT name AS n, 1 + 1 AS two FROM {db}.t AS x")).await;
    let columns = r.columns();
    assert_eq!(columns[0].name, "n");
    let source = columns[0].source.as_ref().unwrap();
    assert_eq!(
        (source.database.as_str(), source.table.as_str(), source.alias.as_str(), source.column.as_str()),
        (db.as_str(), "t", "x", "name")
    );
    assert!(columns[1].source.is_none());
}

#[tokio::test]
#[ignore]
async fn affected_rows_and_empty_results() {
    let (s, db) = fixture().await;
    assert_eq!(run(&s, &format!("UPDATE {db}.t SET d = 1")).await.affected_rows(), 3);
    let empty = run(&s, &format!("SELECT id FROM {db}.t WHERE id = 99")).await;
    assert_eq!((empty.row_count(), empty.columns().len()), (0, 1));
}

#[tokio::test]
#[ignore]
async fn run_refuses_two_statements() {
    let (s, db) = fixture().await;
    let e = s.run(format!("SELECT 1; DELETE FROM {db}.t"), Access::ReadWrite).await.err().unwrap();
    assert!(matches!(e, CoreError::InvalidInput { .. }), "{e:?}");
    assert_eq!(run(&s, &format!("SELECT * FROM {db}.t")).await.row_count(), 3);
}

#[tokio::test]
#[ignore]
async fn read_only_access_blocks_writes() {
    let (s, db) = fixture().await;
    let e = s.run(format!("DELETE FROM {db}.t"), Access::ReadOnly).await.err().unwrap();
    assert!(matches!(e, CoreError::Database { .. }), "{e:?}");
    assert_eq!(run(&s, &format!("DELETE FROM {db}.t WHERE id = 3")).await.affected_rows(), 1);
}

#[tokio::test]
#[ignore]
async fn browse_sorts_filters_and_pages() {
    let (s, db) = fixture().await;
    let sort = Some(Sort { column: "id".into(), descending: true });
    let r = s.browse(db.clone(), "t".into(), Some("id > 1 -- comment".into()), sort, 0).await.unwrap();
    assert_eq!(r.rows(0, 10).iter().map(|r| r[0].clone()).collect::<Vec<_>>(), [text("3"), text("2")]);
    let second = s.browse(db, "t".into(), None, None, 2).await.unwrap();
    assert_eq!(second.row_count(), 1);
}

#[tokio::test]
#[ignore]
async fn filter_cannot_run_a_second_statement() {
    let (s, db) = fixture().await;
    for filter in [
        format!("1=1; DELETE FROM {db}.t"),
        format!("1); DELETE FROM {db}.t; SELECT (1"),
        format!("1=1); COMMIT; DELETE FROM {db}.t; -- "),
    ] {
        assert!(s.browse(db.clone(), "t".into(), Some(filter), None, 0).await.is_err());
    }
    assert_eq!(run(&s, &format!("SELECT * FROM {db}.t")).await.row_count(), 3);
}

#[tokio::test]
#[ignore]
async fn bad_filter_is_database_error_and_session_survives() {
    let (s, db) = fixture().await;
    let e = s.browse(db, "t".into(), Some("nope = 1".into()), None, 0).await.err().unwrap();
    assert!(matches!(e, CoreError::Database { .. }), "{e:?}");
    s.ping().await.unwrap();
}

#[tokio::test]
#[ignore]
async fn cancel_stops_a_running_query() {
    let (s, _) = fixture().await;
    let running = {
        let s = s.clone();
        tokio::spawn(async move { s.run("SELECT SLEEP(30)".into(), Access::ReadWrite).await.map(|_| ()) })
    };
    tokio::time::sleep(Duration::from_millis(300)).await;
    let start = Instant::now();
    s.cancel().await.unwrap();
    let _ = running.await.unwrap();
    assert!(start.elapsed() < Duration::from_secs(5));
    s.ping().await.unwrap();
}

#[tokio::test]
#[ignore]
async fn read_only_run_blocks_writing_function() {
    let (s, db) = fixture().await;
    common::execute(&[&format!(
        "CREATE FUNCTION {db}.sneaky() RETURNS INT MODIFIES SQL DATA BEGIN DELETE FROM {db}.t; RETURN 1; END"
    )])
    .await;
    assert!(s.run(format!("SELECT {db}.sneaky()"), Access::ReadOnly).await.is_err());
    assert_eq!(run(&s, &format!("SELECT * FROM {db}.t")).await.row_count(), 3);
}

#[tokio::test]
#[ignore]
async fn closing_stops_a_running_query() {
    let (s, db) = fixture().await;
    let (watcher, _) = fixture().await;
    let sql = format!("SELECT SLEEP(30), '{db}_mark'");
    let running = {
        let (s, sql) = (s.clone(), sql.clone());
        tokio::spawn(async move { s.run(sql, Access::ReadOnly).await.map(|_| ()) })
    };
    let count = format!(
        "SELECT ID FROM information_schema.PROCESSLIST WHERE INFO LIKE '%{db}\\_mark%' AND ID <> CONNECTION_ID()"
    );
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(run(&watcher, &count).await.row_count(), 1);
    let start = Instant::now();
    s.close().await;
    assert!(start.elapsed() < Duration::from_secs(3));
    let _ = running.await.unwrap();
    assert_eq!(run(&watcher, &count).await.row_count(), 0);
}
