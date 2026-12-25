use alloy::primitives::{Address, B256, U256};
use std::time::Instant;

pub const FNV_OFFSET: u64 = 14695981039346656037;
pub const FNV_PRIME: u64 = 1099511628211;
pub const POOL_N: usize = 33000;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Verify,
    Loop,
}

pub type RowFn = fn(&mut crate::fixtures::Ctx, Mode, usize) -> u64;

pub struct RowDef {
    pub id: &'static str,
    pub iters: usize,
    pub alloc_n: usize,
    pub run: RowFn,
}

pub struct RowResult {
    pub id: &'static str,
    pub na: bool,
    pub checksum: u64,
    pub ns: f64,
    pub cpu_ns: f64,
    pub allocs: f64,
    pub bytes: f64,
    pub peak: i64,
}

#[inline]
pub fn fnv_bytes(mut h: u64, data: &[u8]) -> u64 {
    for &b in data {
        h ^= b as u64;
        h = h.wrapping_mul(FNV_PRIME);
    }
    h
}

#[inline]
pub fn fnv_u8(h: u64, v: u8) -> u64 {
    fnv_bytes(h, &[v])
}


#[inline]
pub fn fnv_u64(h: u64, v: u64) -> u64 {
    fnv_bytes(h, &v.to_be_bytes())
}

#[inline]
pub fn fnv_hash(h: u64, v: B256) -> u64 {
    fnv_bytes(h, v.as_slice())
}

#[inline]
pub fn fnv_addr(h: u64, v: Address) -> u64 {
    fnv_bytes(h, v.as_slice())
}

#[inline]
pub fn fnv_u256(h: u64, v: U256) -> u64 {
    fnv_bytes(h, &v.to_be_bytes::<32>())
}


#[inline]
pub fn hex_nibble(c: u8) -> Option<u8> {
    match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        b'A'..=b'F' => Some(c - b'A' + 10),
        _ => None,
    }
}


#[inline]
pub fn consume_bytes(sink: &mut u64, data: &[u8]) {
    *sink = fnv_bytes(*sink, data);
}

#[inline]
pub fn consume_hash(sink: &mut u64, h: B256) {
    consume_bytes(sink, h.as_slice());
}

#[cfg(target_os = "linux")]
pub fn cpu_now_ns() -> Option<u64> {
    let mut ts: libc::timespec = unsafe { std::mem::zeroed() };
    let rc = unsafe { libc::clock_gettime(libc::CLOCK_PROCESS_CPUTIME_ID, &mut ts) };
    if rc != 0 {
        return None;
    }
    Some((ts.tv_sec as u64) * 1_000_000_000 + ts.tv_nsec as u64)
}

#[cfg(not(target_os = "linux"))]
pub fn cpu_now_ns() -> Option<u64> {
    None
}

pub fn measure_loop(run: RowFn, ctx: &mut crate::fixtures::Ctx, iters: usize) -> (f64, Option<f64>) {
    let c0 = cpu_now_ns();
    let t0 = Instant::now();
    let sink = std::hint::black_box(run(ctx, Mode::Loop, iters));
    let elapsed = t0.elapsed().as_nanos() as f64 / iters as f64;
    let cpu = match (c0, cpu_now_ns()) {
        (Some(a), Some(b)) if b > a => Some((b - a) as f64 / iters as f64),
        _ => None,
    };
    std::hint::black_box(sink);
    (elapsed, cpu)
}

fn write_json_string(out: &mut String, s: &str) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            _ => out.push(c),
        }
    }
    out.push('"');
}

fn write_canonical_value(out: &mut String, v: &serde_json::Value) {
    match v {
        serde_json::Value::Null => out.push_str("null"),
        serde_json::Value::Bool(b) => out.push_str(if *b { "true" } else { "false" }),
        serde_json::Value::Number(n) => out.push_str(&n.to_string()),
        serde_json::Value::String(s) => write_json_string(out, s),
        serde_json::Value::Array(items) => {
            out.push('[');
            for (i, item) in items.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                write_canonical_value(out, item);
            }
            out.push(']');
        }
        serde_json::Value::Object(map) => {
            let mut keys: Vec<&String> = map.keys().collect();
            keys.sort();
            out.push('{');
            for (i, key) in keys.into_iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                write_json_string(out, key);
                out.push(':');
                write_canonical_value(out, &map[key]);
            }
            out.push('}');
        }
    }
}

pub fn canonical_json(src: &str) -> Option<String> {
    let value: serde_json::Value = serde_json::from_str(src).ok()?;
    let mut out = String::new();
    write_canonical_value(&mut out, &value);
    Some(out)
}
