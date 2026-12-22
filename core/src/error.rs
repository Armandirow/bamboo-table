#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum CoreError {
    #[error("Unreachable: {message}")]
    Unreachable { message: String },
    #[error("Timed out")]
    Timeout,
    #[error("{message}")]
    InvalidInput { message: String },
    #[error("{message}")]
    Auth { message: String },
    #[error("{message}")]
    Database { message: String },
    #[error("Connection lost: {message}")]
    ConnectionLost { message: String },
    #[error("SSH tunnel: {message}")]
    Tunnel { message: String },
    #[error("{message}")]
    Conflict { message: String },
}
