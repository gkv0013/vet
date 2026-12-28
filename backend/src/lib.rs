mod access;
pub mod api;
pub mod auth;
mod clinic;
mod connectors;
mod contract;
pub mod db;
mod desk;
pub mod domain;
pub mod error;
mod expansion;
mod hospital;
mod masters;
mod metrics;
mod operations;
mod page;
mod practice;
mod registers;
mod rooms;
pub mod seed;

use argon2::{password_hash::SaltString, Argon2, PasswordHasher};
use serde_json::Value;
use sqlx::{
    postgres::{PgListener, PgPoolOptions},
    PgPool,
};
use std::sync::Arc;
use tokio::sync::{broadcast, Semaphore};

#[derive(Clone)]
pub struct AppState {
    pub pool: PgPool,
    pub secure_cookie: bool,
    pub catalog: Arc<Value>,
    pub dummy_password_hash: Arc<String>,
    pub changes: broadcast::Sender<String>,
    pub password_slots: Arc<Semaphore>,
}
pub async fn initialize() -> Result<AppState, Box<dyn std::error::Error>> {
    dotenvy::dotenv().ok();
    let url = std::env::var("DATABASE_URL")?;
    let demo = std::env::var("DEMO_MODE").as_deref() == Ok("true");
    let secure_cookie = std::env::var("COOKIE_SECURE").as_deref() != Ok("false");
    if !secure_cookie && !demo {
        return Err("Insecure cookies are only permitted in explicit DEMO_MODE".into());
    }
    if let Ok(migration_url) = std::env::var("MIGRATION_DATABASE_URL") {
        let migrator = PgPoolOptions::new()
            .max_connections(2)
            .connect(&migration_url)
            .await?;
        sqlx::migrate!().run(&migrator).await?;
        if demo {
            seed::seed(&migrator, &std::env::var("DEMO_PASSWORD")?).await?;
        }
        migrator.close().await;
    }
    let pool = PgPoolOptions::new()
        .max_connections(std::env::var("API_POOL_SIZE").ok().and_then(|n| n.parse::<u32>().ok()).unwrap_or(16).clamp(2,128))
        .after_connect(|conn,_| Box::pin(async move {
            sqlx::query("SELECT set_config('statement_timeout','15s',false),set_config('lock_timeout','3s',false),set_config('idle_in_transaction_session_timeout','20s',false)").execute(conn).await?;
            Ok(())
        }))
        .acquire_timeout(std::time::Duration::from_secs(8))
        .connect(&url)
        .await?;
    let bypass: bool = sqlx::query_scalar(
        "SELECT rolsuper OR rolbypassrls FROM pg_roles WHERE rolname=current_user",
    )
    .fetch_one(&pool)
    .await?;
    if bypass {
        return Err("DATABASE_URL must use a non-superuser role without BYPASSRLS; use MIGRATION_DATABASE_URL for schema administration".into());
    }
    let unprotected:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relname=ANY(ARRAY['owners','animals','admissions','care_tasks','lab_results','handovers','module_records','register_events','operation_events','master_entries','clinic_entries','clinic_journal','clinic_history','clinical_revisions','booking_access','ward_observations','desk_records','exchange_jobs','audit_events','command_receipts','outbox']) AND (NOT c.relrowsecurity OR NOT c.relforcerowsecurity))").fetch_one(&pool).await?;
    if unprotected {
        return Err("Tenant business tables must have ENABLE and FORCE ROW LEVEL SECURITY".into());
    }
    let salt = SaltString::generate(&mut rand::rngs::OsRng);
    let dummy = Argon2::default()
        .hash_password(auth::random_token().as_bytes(), &salt)
        .map_err(|_| "Password initialization failed")?
        .to_string();
    let catalog: Value = serde_json::from_str(include_str!("../../docs/module-catalog.json"))?;
    let (changes, _) = broadcast::channel(256);
    let state = AppState {
        pool,
        secure_cookie,
        catalog: Arc::new(catalog),
        dummy_password_hash: Arc::new(dummy),
        changes,
        password_slots: Arc::new(Semaphore::new(4)),
    };
    let sender = state.changes.clone();
    tokio::spawn(async move {
        loop {
            let run = async {
                let mut listener = PgListener::connect(&url).await?;
                listener.listen("vet_changes").await?;
                loop {
                    let notification = listener.recv().await?;
                    let _ = sender.send(notification.payload().to_owned());
                }
                #[allow(unreachable_code)]
                Ok::<(), sqlx::Error>(())
            }
            .await;
            if run.is_err() {
                tracing::warn!("live notification connection lost; reconnecting");
                tokio::time::sleep(std::time::Duration::from_secs(2)).await;
            }
        }
    });
    Ok(state)
}
