mod common;

use bamboo_core::mariadb::TableKind;

async fn fixture() -> (std::sync::Arc<bamboo_core::mariadb::MariaSession>, String) {
    let session = common::session().await;
    let db = common::unique_db();
    common::execute(&[
        &format!("DROP DATABASE IF EXISTS {db}"),
        &format!("CREATE DATABASE {db}"),
        &format!("CREATE TABLE {db}.orders (id INT AUTO_INCREMENT PRIMARY KEY, customer VARCHAR(50) NOT NULL, note TEXT, total DECIMAL(8,2) DEFAULT 0.00, KEY by_customer (customer, total), UNIQUE KEY u_note (note(20)))"),
        &format!("CREATE VIEW {db}.big_orders AS SELECT id FROM {db}.orders WHERE total > 100"),
        &format!("CREATE TABLE {db}.`we``ird name` (a INT)"),
    ])
    .await;
    (session, db)
}

#[tokio::test]
#[ignore]
async fn lists_databases_and_tables_sorted() {
    let (session, db) = fixture().await;
    assert!(session.databases().await.unwrap().contains(&db));
    let tables = session.tables(db).await.unwrap();
    let names: Vec<_> = tables.iter().map(|t| t.name.as_str()).collect();
    assert_eq!(names, ["big_orders", "orders", "we`ird name"]);
    assert_eq!(tables[0].kind, TableKind::View);
    assert_eq!(tables[1].kind, TableKind::Table);
    assert_eq!(tables[1].engine.as_deref(), Some("InnoDB"));
}

#[tokio::test]
#[ignore]
async fn structure_has_columns_and_indexes_in_order() {
    let (session, db) = fixture().await;
    let s = session.structure(db, "orders".into()).await.unwrap();
    let names: Vec<_> = s.columns.iter().map(|c| c.name.as_str()).collect();
    assert_eq!(names, ["id", "customer", "note", "total"]);
    assert_eq!(s.columns[0].extra, "auto_increment");
    assert!(!s.columns[1].nullable && s.columns[2].nullable);
    assert_eq!(s.columns[3].type_name, "decimal(8,2)");
    assert_eq!(s.columns[3].default.as_deref(), Some("0.00"));
    assert_eq!(s.indexes[0].name, "PRIMARY");
    assert!(s.indexes[0].primary && s.indexes[0].unique);
    let composite = s.indexes.iter().find(|i| i.name == "by_customer").unwrap();
    assert_eq!(composite.columns, ["customer", "total"]);
    assert!(!composite.unique);
}

#[tokio::test]
#[ignore]
async fn quoted_names_work() {
    let (session, db) = fixture().await;
    let s = session.structure(db, "we`ird name".into()).await.unwrap();
    assert_eq!(s.columns.len(), 1);
}

#[tokio::test]
#[ignore]
async fn columns_of_every_table_and_view() {
    let (session, db) = fixture().await;
    let columns: Vec<(String, Vec<String>)> =
        session.columns(db).await.unwrap().into_iter().map(|t| (t.table, t.columns)).collect();
    let expected: Vec<(String, Vec<String>)> = [
        ("big_orders", vec!["id"]),
        ("orders", vec!["id", "customer", "note", "total"]),
        ("we`ird name", vec!["a"]),
    ]
    .into_iter()
    .map(|(t, c)| (t.into(), c.into_iter().map(String::from).collect()))
    .collect();
    assert_eq!(columns, expected);
}
