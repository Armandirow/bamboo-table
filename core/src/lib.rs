mod endpoint;

pub use endpoint::check_endpoint;

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum CoreError {
    #[error("Unreachable: {message}")]
    Unreachable { message: String },
    #[error("Timed out")]
    Timeout,
    #[error("{message}")]
    InvalidInput { message: String },
}

#[uniffi::export]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}
