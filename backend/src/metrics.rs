use crate::{error::ApiResult, AppState};
use axum::{extract::State, http::StatusCode};
use serde_json::{json, Value};
use std::{
    sync::atomic::{AtomicU64, Ordering::Relaxed},
    time::Duration,
};

static REQUESTS: AtomicU64 = AtomicU64::new(0);
static FAILURES: AtomicU64 = AtomicU64::new(0);
static THROTTLED: AtomicU64 = AtomicU64::new(0);
static SLOW: AtomicU64 = AtomicU64::new(0);

pub fn observe(status: StatusCode, elapsed: Duration) {
    REQUESTS.fetch_add(1, Relaxed);
    if status.is_server_error() {
        FAILURES.fetch_add(1, Relaxed);
    }
    if status == StatusCode::TOO_MANY_REQUESTS {
        THROTTLED.fetch_add(1, Relaxed);
    }
    if elapsed >= Duration::from_secs(2) {
        SLOW.fetch_add(1, Relaxed);
    }
}

pub fn summary() -> Value {
    json!({"total":REQUESTS.load(Relaxed),"errors":FAILURES.load(Relaxed),"throttled":THROTTLED.load(Relaxed),"slow":SLOW.load(Relaxed)})
}

// Internal Compose network only. Identifiers, hosts, paths and request values are excluded.
pub async fn scrape(State(s): State<AppState>) -> ApiResult<String> {
    let (deadlocks,blocked):(i64,i64)=sqlx::query_as("SELECT deadlocks,(SELECT count(*) FROM pg_stat_activity WHERE datname=current_database() AND wait_event_type='Lock') FROM pg_stat_database WHERE datname=current_database()").fetch_one(&s.pool).await?;
    let mut out = String::new();
    for (metric, value) in [
        ("requests_total", REQUESTS.load(Relaxed)),
        ("errors_total", FAILURES.load(Relaxed)),
        ("throttled_total", THROTTLED.load(Relaxed)),
        ("slow_total", SLOW.load(Relaxed)),
        ("pool_size", u64::from(s.pool.size())),
        ("pool_idle", s.pool.num_idle() as u64),
        ("deadlocks_total", deadlocks as u64),
        ("lock_waits", blocked as u64),
    ] {
        out.push_str(&format!("vet_{metric} {value}\n"));
    }
    Ok(out)
}
