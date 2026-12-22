#![allow(dead_code)]
use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};

use bamboo_core::mariadb::{MariaConfig, MariaSession};
use mysql_async::prelude::Queryable;
use mysql_async::{Conn, OptsBuilder};

pub fn config() -> MariaConfig {
    MariaConfig {
        host: "127.0.0.1".into(),
        port: 33306,
        user: "root".into(),
        password: Some("bamboo-test-pw".into()),
        database: None,
        tls: false,
        tunnel: None,
    }
}

pub async fn session() -> Arc<MariaSession> {
    MariaSession::connect(config())
        .await
        .expect("test server (scripts/test-db.sh up)")
}

/// A database name no other test is using.
pub fn unique_db() -> String {
    static NEXT: AtomicU32 = AtomicU32::new(0);
    format!("t_{}_{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed))
}

/// Sets up fixtures over a connection of its own, independent of the code under test.
pub async fn execute(statements: &[&str]) {
    let c = config();
    let opts = OptsBuilder::default()
        .ip_or_hostname(c.host)
        .tcp_port(c.port)
        .user(Some(c.user))
        .pass(c.password);
    let mut conn = Conn::new(opts).await.expect("test server (scripts/test-db.sh up)");
    for sql in statements {
        conn.query_drop(*sql).await.unwrap_or_else(|e| panic!("{sql}: {e}"));
    }
    conn.disconnect().await.unwrap();
}
