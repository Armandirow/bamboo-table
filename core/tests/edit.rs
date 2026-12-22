mod common;

use std::sync::Arc;

use bamboo_core::CoreError;
use bamboo_core::mariadb::{Access, Cell, ColumnValue, EditTarget, MariaSession, RowChange, preview_sql};

async fn fixture() -> (Arc<MariaSession>, String) {
    let db = common::unique_db();
    common::execute(&[
        &format!("DROP DATABASE IF EXISTS {db}"),
        &format!("CREATE DATABASE {db}"),
        &format!("CREATE TABLE {db}.t (id INT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(10), qty INT NOT NULL DEFAULT 7, f FLOAT, d DECIMAL(10,2), l VARCHAR(20) CHARACTER SET latin1, at DATETIME(6), twice INT AS (qty * 2) VIRTUAL, b BLOB)"),
        &format!("INSERT INTO {db}.t (id, name, qty, f, d, l, at) VALUES (1, 'one', 1, 0.1, 10.00, 'café', '2026-01-02 03:04:05'), (2, 'two', 2, 3.14159, 2.50, NULL, NULL)"),
        &format!("CREATE TABLE {db}.pair (a INT, b VARCHAR(5), v INT, PRIMARY KEY (a, b))"),
        &format!("CREATE TABLE {db}.uniq (code VARCHAR(5) NOT NULL UNIQUE, v INT)"),
        &format!("CREATE TABLE {db}.nullable_uniq (code VARCHAR(5) UNIQUE, v INT)"),
        &format!("CREATE TABLE {db}.nokey (v INT)"),
        &format!("CREATE TABLE {db}.big (id BIGINT UNSIGNED PRIMARY KEY, v INT)"),
        &format!("INSERT INTO {db}.big VALUES (18446744073709551615, 1), (18446744073709551614, 1)"),
        &format!("CREATE TABLE {db}.isam (id INT PRIMARY KEY) ENGINE=MyISAM"),
        &format!("CREATE VIEW {db}.v AS SELECT id, name FROM {db}.t"),
    ])
    .await;
    (common::session().await, db)
}

async fn target(s: &Arc<MariaSession>, sql: String) -> EditTarget {
    let result = s.run(sql, Access::ReadWrite).await.unwrap();
    s.edit_target(result).await.unwrap()
}

async fn read_only_reason(s: &Arc<MariaSession>, sql: String) -> String {
    match target(s, sql.clone()).await {
        EditTarget::ReadOnly { reason } => reason,
        other => panic!("{sql}: {other:?}"),
    }
}

fn value(column: &str, value: Option<&str>) -> ColumnValue {
    ColumnValue { column: column.into(), value: value.map(String::from) }
}

fn update(db: &str, table: &str, key: Vec<ColumnValue>, old: Vec<ColumnValue>, new: Vec<ColumnValue>) -> RowChange {
    RowChange::Update { database: db.into(), table: table.into(), key, old, new }
}

fn id(n: &str) -> Vec<ColumnValue> {
    vec![value("id", Some(n))]
}

/// The row's values as the grid would hold them.
async fn row(s: &Arc<MariaSession>, sql: String) -> Vec<Option<String>> {
    let r = s.run(sql, Access::ReadWrite).await.unwrap();
    r.rows(0, 1)
        .remove(0)
        .into_iter()
        .map(|c| match c {
            Cell::Null => None,
            Cell::Text { value, .. } => Some(value),
            Cell::Binary { .. } => Some("<binary>".into()),
        })
        .collect()
}

#[tokio::test]
#[ignore]
async fn plain_table_is_editable_except_generated_and_binary() {
    let (s, db) = fixture().await;
    match target(&s, format!("SELECT id, name, qty, twice, b, 1 + 1, name FROM {db}.t")).await {
        EditTarget::Editable { database, table, key, editable } => {
            assert_eq!((database, table), (db, "t".to_string()));
            assert_eq!(key, [0]);
            assert_eq!(editable, [true, true, true, false, false, false, false]);
        }
        other => panic!("{other:?}"),
    }
}

#[tokio::test]
#[ignore]
async fn composite_and_unique_keys_work() {
    let (s, db) = fixture().await;
    let key_of = |t: EditTarget| match t {
        EditTarget::Editable { key, .. } => key,
        other => panic!("{other:?}"),
    };
    assert_eq!(key_of(target(&s, format!("SELECT v, b, a FROM {db}.pair")).await), [2, 1]);
    assert_eq!(key_of(target(&s, format!("SELECT * FROM {db}.uniq")).await), [0]);
}

#[tokio::test]
#[ignore]
async fn read_only_reasons() {
    let (s, db) = fixture().await;
    for (sql, expected) in [
        (format!("SELECT * FROM {db}.nokey"), "key"),
        (format!("SELECT * FROM {db}.nullable_uniq"), "key"),
        (format!("SELECT name FROM {db}.t"), "key"),
        (format!("SELECT a, v FROM {db}.pair"), "key"),
        (format!("SELECT * FROM {db}.v"), ""),
        (format!("SELECT x.id, y.name FROM {db}.t x JOIN {db}.t y ON y.id = x.id + 1"), "several"),
        (format!("SELECT t.id, pair.v FROM {db}.t, {db}.pair"), "several"),
        (format!("SELECT id, name FROM {db}.t UNION SELECT a, b FROM {db}.pair"), ""),
        (format!("SELECT * FROM {db}.isam"), "transaction"),
        ("SELECT 1".to_string(), "table"),
    ] {
        let reason = read_only_reason(&s, sql.clone()).await;
        assert!(reason.contains(expected), "{sql}: {reason}");
    }
}

#[tokio::test]
#[ignore]
async fn update_applies_and_null_differs_from_empty() {
    let (s, db) = fixture().await;
    let changes = vec![
        update(&db, "t", id("1"), vec![value("name", Some("one"))], vec![value("name", Some(""))]),
        update(&db, "t", id("2"), vec![value("name", Some("two"))], vec![value("name", None)]),
    ];
    assert_eq!(s.apply(changes).await.unwrap(), 2);
    assert_eq!(row(&s, format!("SELECT name FROM {db}.t WHERE id = 1")).await, [Some("".into())]);
    assert_eq!(row(&s, format!("SELECT name FROM {db}.t WHERE id = 2")).await, [None]);
}

#[tokio::test]
#[ignore]
async fn unchanged_old_values_never_conflict() {
    let (s, db) = fixture().await;
    for n in ["1", "2"] {
        let sql = format!("SELECT name, qty, f, d, l, at FROM {db}.t WHERE id = {n}");
        let old = row(&s, sql).await;
        let old = ["name", "qty", "f", "d", "l", "at"].iter().zip(&old).map(|(c, v)| value(c, v.as_deref())).collect();
        let change = update(&db, "t", id(n), old, vec![value("qty", Some("9"))]);
        s.apply(vec![change]).await.unwrap_or_else(|e| panic!("row {n}: {e}"));
    }
}

#[tokio::test]
#[ignore]
async fn changed_row_is_conflict_and_writes_nothing() {
    let (s, db) = fixture().await;
    // Someone else only changes the case.
    common::execute(&[&format!("UPDATE {db}.t SET name = 'TWO' WHERE id = 2")]).await;
    let changes = vec![
        update(&db, "t", id("1"), vec![value("qty", Some("1"))], vec![value("qty", Some("100"))]),
        update(&db, "t", id("2"), vec![value("name", Some("two"))], vec![value("name", Some("x"))]),
    ];
    let e = s.apply(changes).await.unwrap_err();
    assert!(matches!(e, CoreError::Conflict { .. }), "{e:?}");
    assert_eq!(row(&s, format!("SELECT qty FROM {db}.t WHERE id = 1")).await, [Some("1".into())]);
}

#[tokio::test]
#[ignore]
async fn deleted_row_is_conflict() {
    let (s, db) = fixture().await;
    common::execute(&[&format!("DELETE FROM {db}.t WHERE id = 2")]).await;
    let change = RowChange::Delete { database: db.clone(), table: "t".into(), key: id("2"), old: vec![] };
    assert!(matches!(s.apply(vec![change]).await, Err(CoreError::Conflict { .. })));
}

#[tokio::test]
#[ignore]
async fn huge_keys_hit_only_their_row() {
    let (s, db) = fixture().await;
    let change = update(&db, "big", id("18446744073709551614"), vec![value("v", Some("1"))], vec![value("v", Some("5"))]);
    s.apply(vec![change]).await.unwrap();
    assert_eq!(row(&s, format!("SELECT v FROM {db}.big WHERE id = 18446744073709551615")).await, [Some("1".into())]);
}

#[tokio::test]
#[ignore]
async fn insert_and_delete() {
    let (s, db) = fixture().await;
    let insert = RowChange::Insert { database: db.clone(), table: "t".into(), values: vec![value("name", Some("new"))] };
    let delete = RowChange::Delete { database: db.clone(), table: "t".into(), key: id("1"), old: vec![value("name", Some("one"))] };
    assert_eq!(s.apply(vec![insert, delete]).await.unwrap(), 2);
    assert_eq!(row(&s, format!("SELECT qty FROM {db}.t WHERE name = 'new'")).await, [Some("7".into())]);
    assert_eq!(s.run(format!("SELECT * FROM {db}.t"), Access::ReadWrite).await.unwrap().row_count(), 2);
}

#[tokio::test]
#[ignore]
async fn errors_roll_back_and_nothing_is_cut_silently() {
    let (s, db) = fixture().await;
    for bad in [value("name", Some("much too long for ten")), value("qty", Some("abc")), value("qty", None)] {
        let changes = vec![
            update(&db, "t", id("1"), vec![], vec![value("qty", Some("100"))]),
            update(&db, "t", id("2"), vec![], vec![bad]),
        ];
        let e = s.apply(changes).await.unwrap_err();
        assert!(matches!(e, CoreError::Database { .. }), "{e:?}");
        assert_eq!(row(&s, format!("SELECT qty FROM {db}.t WHERE id = 1")).await, [Some("1".into())]);
    }
}

#[test]
fn preview_shows_literal_sql() {
    let sql = preview_sql(vec![
        update("d", "t", id("1"), vec![], vec![value("name", Some("O'Hara\\")), value("qty", None)]),
        RowChange::Insert { database: "d".into(), table: "t".into(), values: vec![] },
        RowChange::Delete { database: "d".into(), table: "t".into(), key: id("2"), old: vec![] },
    ]);
    assert_eq!(sql, [
        r"UPDATE `d`.`t` SET `name` = 'O\'Hara\\', `qty` = NULL WHERE `id` = '1';",
        "INSERT INTO `d`.`t` () VALUES ();",
        "DELETE FROM `d`.`t` WHERE `id` = '2';",
    ]);
}
