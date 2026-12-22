mod common;

use bamboo_core::CoreError;
use bamboo_core::mariadb::{MariaConfig, MariaSession};

async fn error_of(config: MariaConfig) -> CoreError {
    match MariaSession::connect(config).await {
        Ok(_) => panic!("connected"),
        Err(e) => e,
    }
}

#[tokio::test]
#[ignore]
async fn connects_and_reports_version() {
    let session = common::session().await;
    assert!(session.server_version().starts_with("10.11"), "{}", session.server_version());
    session.close().await;
}

#[tokio::test]
#[ignore]
async fn wrong_password_is_auth_error_without_the_password() {
    let e = error_of(MariaConfig { password: Some("hunter2-secret".into()), ..common::config() }).await;
    assert!(matches!(e, CoreError::Auth { .. }), "{e:?}");
    assert!(!format!("{e:?} {e}").contains("hunter2"));
}

#[tokio::test]
#[ignore]
async fn closed_port_is_unreachable() {
    let e = error_of(MariaConfig { port: 1, ..common::config() }).await;
    assert!(matches!(e, CoreError::Unreachable { .. }), "{e:?}");
}

#[tokio::test]
#[ignore]
async fn unknown_database_is_database_error() {
    let e = error_of(MariaConfig { database: Some("nope_nope".into()), ..common::config() }).await;
    assert!(matches!(e, CoreError::Database { .. }), "{e:?}");
}

#[tokio::test]
#[ignore]
async fn connect_times_out() {
    let start = std::time::Instant::now();
    let e = error_of(MariaConfig { host: "10.255.255.1".into(), ..common::config() }).await;
    assert!(matches!(e, CoreError::Timeout | CoreError::Unreachable { .. }), "{e:?}");
    assert!(start.elapsed().as_secs() < 15);
}
