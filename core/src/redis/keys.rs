//! Listing keys and reading their values, never more than a bounded part.

use ::redis::{Cmd, FromRedisValue, Value, cmd};

use super::RedisSession;
use crate::CoreError;

/// Elements shown of a collection.
const ITEMS: usize = 200;
/// Bytes shown of one piece of text.
pub(crate) const TEXT: usize = 1_048_576;

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RedisText {
    pub text: String,
    /// Not text: the bytes are written as `\xNN`.
    pub binary: bool,
    pub cut: bool,
}

#[derive(Debug, uniffi::Record)]
pub struct ScanPage {
    pub keys: Vec<Vec<u8>>,
    /// Where to continue; 0 when the whole keyspace was seen.
    pub cursor: u64,
}

#[derive(Debug, PartialEq, uniffi::Record)]
pub struct RedisField {
    pub name: RedisText,
    pub value: RedisText,
}

#[derive(Debug, PartialEq, uniffi::Record)]
pub struct RedisScored {
    pub member: RedisText,
    pub score: f64,
}

#[derive(Debug, PartialEq, uniffi::Record)]
pub struct RedisEntry {
    pub id: String,
    pub fields: Vec<RedisField>,
}

#[derive(Debug, PartialEq, uniffi::Enum)]
pub enum RedisValue {
    Text { value: RedisText },
    Fields { fields: Vec<RedisField> },
    Items { items: Vec<RedisText> },
    Scored { items: Vec<RedisScored> },
    /// Newest first.
    Entries { entries: Vec<RedisEntry> },
    Unsupported,
}

#[derive(Debug, PartialEq, uniffi::Record)]
pub struct KeyDetail {
    pub type_name: String,
    /// None when the key does not expire.
    pub ttl_ms: Option<u64>,
    /// Bytes of a string, elements of anything else.
    pub size: u64,
    pub value: RedisValue,
    /// Only part of the value is here.
    pub more: bool,
}

/// At most `limit` bytes, as text.
pub(crate) fn text(bytes: &[u8], limit: usize) -> RedisText {
    let cut = bytes.len() > limit;
    let part = &bytes[..bytes.len().min(limit)];
    let readable = match std::str::from_utf8(part) {
        Ok(text) => Some(text),
        // The cut fell inside a character.
        Err(e) if cut && e.error_len().is_none() => std::str::from_utf8(&part[..e.valid_up_to()]).ok(),
        Err(_) => None,
    };
    match readable {
        Some(text) => RedisText { text: text.into(), binary: false, cut },
        None => RedisText { text: part.escape_ascii().to_string(), binary: true, cut },
    }
}

pub(crate) fn command(name: &str, key: &[u8]) -> Cmd {
    let mut command = cmd(name);
    command.arg(key);
    command
}

pub(crate) fn parse<T: FromRedisValue>(value: Value) -> Result<T, CoreError> {
    T::from_redis_value(value).map_err(|e| CoreError::Database { message: e.to_string() })
}

impl RedisSession {
    pub(crate) async fn one<T: FromRedisValue>(&self, command: Cmd) -> Result<T, CoreError> {
        let value = self.read::<Value>(vec![command]).await?.pop().unwrap_or(Value::Nil);
        parse(value)
    }

    /// Size and value, by type.
    async fn value(&self, type_name: &str, key: &[u8]) -> Result<(u64, RedisValue), CoreError> {
        let item = |bytes: Vec<u8>| text(&bytes, TEXT);
        let fields = |flat: Vec<Vec<u8>>| -> Vec<RedisField> {
            flat.chunks_exact(2)
                .map(|pair| RedisField { name: text(&pair[0], TEXT), value: text(&pair[1], TEXT) })
                .collect()
        };
        Ok(match type_name {
            "string" => {
                let size = self.one(command("STRLEN", key)).await?;
                let mut read = command("GETRANGE", key);
                // One byte more than shown, so that `text` sees there is more.
                read.arg(0).arg(TEXT);
                let bytes: Vec<u8> = self.one(read).await?;
                (size, RedisValue::Text { value: item(bytes) })
            }
            "hash" => {
                let size = self.one(command("HLEN", key)).await?;
                let mut found = fields(self.gather("HSCAN", key, ITEMS * 2).await?);
                found.truncate(ITEMS);
                (size, RedisValue::Fields { fields: found })
            }
            "set" => {
                let size = self.one(command("SCARD", key)).await?;
                let mut found = self.gather("SSCAN", key, ITEMS).await?;
                found.truncate(ITEMS);
                (size, RedisValue::Items { items: found.into_iter().map(item).collect() })
            }
            "list" => {
                let size = self.one(command("LLEN", key)).await?;
                let mut read = command("LRANGE", key);
                read.arg(0).arg(ITEMS - 1);
                let found: Vec<Vec<u8>> = self.one(read).await?;
                (size, RedisValue::Items { items: found.into_iter().map(item).collect() })
            }
            "zset" => {
                let size = self.one(command("ZCARD", key)).await?;
                let mut read = command("ZRANGE", key);
                read.arg(0).arg(ITEMS - 1).arg("WITHSCORES");
                let found: Vec<(Vec<u8>, f64)> = self.one(read).await?;
                let items = found.into_iter().map(|(m, score)| RedisScored { member: item(m), score }).collect();
                (size, RedisValue::Scored { items })
            }
            "stream" => {
                let size = self.one(command("XLEN", key)).await?;
                let mut read = command("XREVRANGE", key);
                read.arg("+").arg("-").arg("COUNT").arg(ITEMS);
                let found: Vec<(String, Vec<Vec<u8>>)> = self.one(read).await?;
                let entries = found.into_iter().map(|(id, flat)| RedisEntry { id, fields: fields(flat) }).collect();
                (size, RedisValue::Entries { entries })
            }
            _ => (0, RedisValue::Unsupported),
        })
    }

    /// Repeats HSCAN or SSCAN until `enough` pieces are here or there are no more.
    async fn gather(&self, scan: &str, key: &[u8], enough: usize) -> Result<Vec<Vec<u8>>, CoreError> {
        let (mut found, mut cursor) = (Vec::new(), 0u64);
        loop {
            let mut read = command(scan, key);
            read.arg(cursor).arg("COUNT").arg(ITEMS);
            let (next, part): (u64, Vec<Vec<u8>>) = self.one(read).await?;
            found.extend(part);
            cursor = next;
            if cursor == 0 || found.len() >= enough {
                return Ok(found);
            }
        }
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl RedisSession {
    /// One step through the keyspace; a step may find nothing and still not be the last.
    pub async fn scan_keys(&self, pattern: String, cursor: u64) -> Result<ScanPage, CoreError> {
        let mut scan = cmd("SCAN");
        scan.arg(cursor).arg("MATCH").arg(pattern).arg("COUNT").arg(1000);
        let (cursor, keys) = self.one(scan).await?;
        Ok(ScanPage { keys, cursor })
    }

    /// None when there is no such key.
    pub async fn key(&self, name: Vec<u8>) -> Result<Option<KeyDetail>, CoreError> {
        let mut answers = self.read::<Value>(vec![command("TYPE", &name), command("PTTL", &name)]).await?.into_iter();
        let mut next = || answers.next().unwrap_or(Value::Nil);
        let type_name: String = parse(next())?;
        let ttl: i64 = parse(next())?;
        if type_name == "none" {
            return Ok(None);
        }
        let (size, value) = self.value(&type_name, &name).await?;
        let more = match &value {
            RedisValue::Text { value } => value.cut,
            RedisValue::Fields { fields } => size > fields.len() as u64,
            RedisValue::Items { items } => size > items.len() as u64,
            RedisValue::Scored { items } => size > items.len() as u64,
            RedisValue::Entries { entries } => size > entries.len() as u64,
            RedisValue::Unsupported => false,
        };
        Ok(Some(KeyDetail { type_name, ttl_ms: u64::try_from(ttl).ok(), size, value, more }))
    }
}
