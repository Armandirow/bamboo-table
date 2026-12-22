#![allow(dead_code)]
use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};

use bamboo_core::mariadb::{MariaConfig, MariaSession};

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
