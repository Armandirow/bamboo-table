pub mod clickhouse;
pub mod elastic;
mod http;
mod relay;
mod endpoint;
mod error;
pub mod mariadb;
pub mod redis;
pub mod tunnel;

pub use endpoint::check_endpoint;
pub use error::CoreError;

uniffi::setup_scaffolding!();

#[uniffi::export]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}
