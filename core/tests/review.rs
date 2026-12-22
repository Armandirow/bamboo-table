mod common;

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use bamboo_core::CoreError;
use bamboo_core::mariadb::{Access, ColumnValue, MariaConfig, MariaSession, RowChange, used_database};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

#[tokio::test]
#[ignore]
async fn transaction_statements_are_refused() {
    let s = common::session().await;
    for sql in [
        "BEGIN", "-- x\nbegin work", "START TRANSACTION", "SET autocommit = 0", "set @@session.autocommit=0",
        "LOCK TABLES t READ", "XA START 'a'", "SAVEPOINT a",
    ] {
        let e = s.run(sql.into(), Access::ReadWrite).await.err().unwrap_or_else(|| panic!("{sql} ran"));
        assert!(matches!(e, CoreError::InvalidInput { .. }), "{sql}: {e:?}");
    }
    for sql in ["COMMIT", "ROLLBACK", "SET @a = 1"] {
        s.run(sql.into(), Access::ReadWrite).await.unwrap_or_else(|e| panic!("{sql}: {e}"));
    }
}

#[tokio::test]
#[ignore]
async fn a_transaction_opened_by_a_procedure_is_never_committed_behind_the_users_back() {
    let db = common::unique_db();
    common::execute(&[
        &format!("DROP DATABASE IF EXISTS {db}"),
        &format!("CREATE DATABASE {db}"),
        &format!("CREATE TABLE {db}.a (id INT PRIMARY KEY)"),
        &format!("INSERT INTO {db}.a VALUES (1), (2)"),
        &format!("CREATE PROCEDURE {db}.drop_two() BEGIN START TRANSACTION; DELETE FROM {db}.a WHERE id = 2; END"),
    ])
    .await;
    let s = common::session().await;
    s.run(format!("CALL {db}.drop_two()"), Access::ReadWrite).await.unwrap();

    let read = s.run("SELECT 1".into(), Access::ReadOnly).await;
    assert!(matches!(read.as_ref().err(), Some(CoreError::Database { .. })));
    let browse = s.browse(db.clone(), "a".into(), None, None, 0).await;
    assert!(browse.is_err());
    let change = RowChange::Delete {
        database: db.clone(),
        table: "a".into(),
        key: vec![ColumnValue { column: "id".into(), value: Some("1".into()) }],
        old: vec![],
    };
    assert!(s.apply(vec![change]).await.is_err());

    s.run("ROLLBACK".into(), Access::ReadWrite).await.unwrap();
    let rows = s.run(format!("SELECT * FROM {db}.a"), Access::ReadOnly).await.unwrap();
    assert_eq!(rows.row_count(), 2);
}

#[test]
fn finds_the_database_a_use_switches_to() {
    for (sql, expected) in [
        ("USE shop", Some("shop")),
        ("-- note\n use `my db`;", Some("my db")),
        ("/* x */ Use `a``b`", Some("a`b")),
        ("SELECT 'use shop'", None),
        ("SHOW TABLES", None),
    ] {
        assert_eq!(used_database(sql.into()).as_deref(), expected, "{sql}");
    }
}

/// Forwards to the test server until frozen, then swallows everything in silence.
async fn freezable_proxy() -> (u16, Arc<AtomicBool>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let frozen = Arc::new(AtomicBool::new(false));
    let flag = frozen.clone();
    let server = common::config();
    tokio::spawn(async move {
        while let Ok((client, _)) = listener.accept().await {
            let upstream = TcpStream::connect((server.host.as_str(), server.port)).await.unwrap();
            let (mut cr, mut cw) = client.into_split();
            let (mut sr, mut sw) = upstream.into_split();
            let flag = flag.clone();
            tokio::spawn(async move {
                let mut buffer = [0; 4096];
                while let Ok(n @ 1..) = cr.read(&mut buffer).await {
                    if !flag.load(Ordering::SeqCst) && sw.write_all(&buffer[..n]).await.is_err() {
                        break;
                    }
                }
            });
            tokio::spawn(async move {
                let _ = tokio::io::copy(&mut sr, &mut cw).await;
            });
        }
    });
    (port, frozen)
}

#[tokio::test]
#[ignore]
async fn a_timed_out_exchange_gives_up_the_connection() {
    let (port, frozen) = freezable_proxy().await;
    let s = MariaSession::connect(MariaConfig { port, ..common::config() }).await.unwrap();
    s.ping().await.unwrap();
    frozen.store(true, Ordering::SeqCst);
    let e = s.ping().await.unwrap_err();
    assert!(matches!(e, CoreError::ConnectionLost { .. }), "{e:?}");
    // The late answer to the abandoned request must never be read as the answer to another.
    frozen.store(false, Ordering::SeqCst);
    let e = s.databases().await.unwrap_err();
    assert!(matches!(e, CoreError::ConnectionLost { .. }), "{e:?}");
}

#[tokio::test]
#[ignore]
async fn counts_rows_with_the_same_guards_as_browsing() {
    let db = common::unique_db();
    common::execute(&[
        &format!("DROP DATABASE IF EXISTS {db}"),
        &format!("CREATE DATABASE {db}"),
        &format!("CREATE TABLE {db}.n (id INT PRIMARY KEY)"),
        &format!("INSERT INTO {db}.n SELECT seq FROM {db}.seq_1_to_1234"),
    ])
    .await;
    let s = common::session().await;
    assert_eq!(s.count(db.clone(), "n".into(), None).await.unwrap(), 1234);
    assert_eq!(s.count(db.clone(), "n".into(), Some("id <= 10 -- ten".into())).await.unwrap(), 10);
    for filter in ["1); DELETE FROM n; -- ", "1); DROP TABLE n; SELECT (1"] {
        assert!(s.count(db.clone(), "n".into(), Some(filter.into())).await.is_err(), "{filter}");
    }
}
