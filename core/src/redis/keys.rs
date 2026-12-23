//! Listing keys and reading their values, never more than a bounded part.

use ::redis::{Cmd, FromRedisValue, Value, cmd};

use super::RedisSession;
use crate::CoreError;

/// Elements shown of a collection.
const ITEMS: usize = 200;
/// Bytes shown of one piece of text.
pub(crate) const TEXT: usize = 1_048_576;
/// Bytes of a collection after which no more of it is read.
const COLLECTION: usize = 4 * TEXT;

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
        let field = |name: &[u8], value: &[u8]| RedisField { name: text(name, TEXT), value: text(value, TEXT) };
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
                let found = self.gather("HSCAN", key, 2).await?;
                let fields = found.chunks_exact(2).map(|pair| field(&pair[0], &pair[1])).collect();
                (size, RedisValue::Fields { fields })
            }
            "set" => {
                let size = self.one(command("SCARD", key)).await?;
                let found = self.gather("SSCAN", key, 1).await?;
                (size, RedisValue::Items { items: found.into_iter().map(item).collect() })
            }
            "list" => {
                let size = self.one(command("LLEN", key)).await?;
                let (mut items, mut budget) = (Vec::new(), Budget::new());
                while let Some(count) = budget.next(items.len()) {
                    let mut read = command("LRANGE", key);
                    read.arg(items.len()).arg(items.len() + count - 1);
                    let found: Vec<Vec<u8>> = self.one(read).await?;
                    let done = found.len() < count;
                    for bytes in found {
                        budget.spend(bytes.len());
                        items.push(item(bytes));
                    }
                    if done {
                        break;
                    }
                }
                (size, RedisValue::Items { items })
            }
            "zset" => {
                let size = self.one(command("ZCARD", key)).await?;
                let (mut items, mut budget) = (Vec::new(), Budget::new());
                while let Some(count) = budget.next(items.len()) {
                    let mut read = command("ZRANGE", key);
                    read.arg(items.len()).arg(items.len() + count - 1).arg("WITHSCORES");
                    let found: Vec<(Vec<u8>, f64)> = self.one(read).await?;
                    let done = found.len() < count;
                    for (member, score) in found {
                        budget.spend(member.len());
                        items.push(RedisScored { member: item(member), score });
                    }
                    if done {
                        break;
                    }
                }
                (size, RedisValue::Scored { items })
            }
            "stream" => {
                let size = self.one(command("XLEN", key)).await?;
                let (mut entries, mut budget) = (Vec::new(), Budget::new());
                let mut newest = String::from("+");
                while let Some(count) = budget.next(entries.len()) {
                    let mut read = command("XREVRANGE", key);
                    read.arg(&newest).arg("-").arg("COUNT").arg(count);
                    let found: Vec<(String, Vec<Vec<u8>>)> = self.one(read).await?;
                    let done = found.len() < count;
                    let older = found.last().and_then(|(id, _)| before(id));
                    for (id, flat) in found {
                        budget.spend(flat.iter().map(Vec::len).sum());
                        let fields = flat.chunks_exact(2).map(|pair| field(&pair[0], &pair[1])).collect();
                        entries.push(RedisEntry { id, fields });
                    }
                    match older {
                        Some(id) if !done => newest = id,
                        _ => break,
                    }
                }
                (size, RedisValue::Entries { entries })
            }
            _ => (0, RedisValue::Unsupported),
        })
    }

    /// Steps of HSCAN or SSCAN, `width` pieces to an element, until enough is here or there is no more.
    async fn gather(&self, scan: &str, key: &[u8], width: usize) -> Result<Vec<Vec<u8>>, CoreError> {
        let (mut found, mut cursor, mut budget) = (Vec::new(), 0u64, Budget::new());
        while let Some(count) = budget.next(found.len() / width) {
            let mut read = command(scan, key);
            read.arg(cursor).arg("COUNT").arg(count);
            let (next, part): (u64, Vec<Vec<u8>>) = self.one(read).await?;
            for element in part.chunks(width) {
                budget.spend(element.iter().map(Vec::len).sum());
            }
            found.extend(part);
            cursor = next;
            if cursor == 0 {
                break;
            }
        }
        // A small collection comes whole, whatever was asked for.
        found.truncate(ITEMS * width);
        Ok(found)
    }
}

/// How many elements to ask for next. It starts with one and asks for more only as far
/// as their size allows, so that large ones are not all downloaded to be thrown away.
struct Budget {
    spent: usize,
    largest: usize,
    step: usize,
}

impl Budget {
    fn new() -> Self {
        Self { spent: 0, largest: 1, step: 1 }
    }

    fn spend(&mut self, bytes: usize) {
        self.spent += bytes;
        self.largest = self.largest.max(bytes);
    }

    /// None when enough elements or bytes are here.
    fn next(&mut self, have: usize) -> Option<usize> {
        if have >= ITEMS || self.spent >= COLLECTION {
            return None;
        }
        let fits = ((COLLECTION - self.spent) / self.largest).max(1);
        let count = self.step.min(fits).min(ITEMS - have);
        self.step = (self.step * 4).min(ITEMS);
        Some(count)
    }
}

/// The stream id just before this one.
fn before(id: &str) -> Option<String> {
    let (time, sequence) = id.split_once('-')?;
    let (time, sequence): (u64, u64) = (time.parse().ok()?, sequence.parse().ok()?);
    match sequence.checked_sub(1) {
        Some(sequence) => Some(format!("{time}-{sequence}")),
        None => Some(format!("{}-{}", time.checked_sub(1)?, u64::MAX)),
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
