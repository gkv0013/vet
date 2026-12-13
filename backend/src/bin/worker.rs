use sqlx::postgres::PgPoolOptions;
#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    dotenvy::dotenv().ok();
    tracing_subscriber::fmt().init();
    let pool = PgPoolOptions::new()
        .max_connections(4)
        .acquire_timeout(std::time::Duration::from_secs(8))
        .after_connect(|conn,_|Box::pin(async move{
          sqlx::query("SELECT set_config('statement_timeout','15s',false),set_config('lock_timeout','3s',false)").execute(conn).await?;
          Ok(())
        }))
        .connect(&std::env::var("DATABASE_URL")?)
        .await?;
    let bypass: bool = sqlx::query_scalar(
        "SELECT rolsuper OR rolbypassrls FROM pg_roles WHERE rolname=current_user",
    )
    .fetch_one(&pool)
    .await?;
    if bypass {
        return Err("Worker requires a non-superuser runtime role".into());
    }
    loop {
        let tenants: Vec<uuid::Uuid> = sqlx::query_scalar("SELECT id FROM tenants")
            .fetch_all(&pool)
            .await?;
        for tenant in tenants {
            let mut tx = pool.begin().await?;
            sqlx::query("SELECT set_config('app.tenant_id',$1,true)")
                .bind(tenant.to_string())
                .execute(&mut *tx)
                .await?;
            // This initial worker completes INTERNAL notification bookkeeping only. No external
            // message, payment or fiscal submission is claimed to have been delivered.
            let processed=sqlx::query("WITH picked AS (SELECT id FROM outbox WHERE tenant_id=$1 AND processed_at IS NULL ORDER BY id FOR UPDATE SKIP LOCKED LIMIT 50) UPDATE outbox SET processed_at=now(),attempts=attempts+1 WHERE tenant_id=$1 AND id IN (SELECT id FROM picked)").bind(tenant).execute(&mut *tx).await?.rows_affected();
            let stalled:bool=sqlx::query_scalar("SELECT EXISTS(SELECT FROM outbox WHERE tenant_id=$1 AND processed_at IS NULL AND created_at<now()-interval '2 minutes')")
                .bind(tenant).fetch_one(&mut *tx).await?;
            tx.commit().await?;
            if stalled {
                tracing::warn!("Internal outbox lag exceeds two minutes");
            }
            if processed > 0 {
                tracing::info!(processed, "internal outbox events processed");
            }
        }
        if let Ok(path) = std::env::var("WORKER_HEARTBEAT") {
            tokio::fs::write(path, b"ok").await?;
        }
        tokio::select! {_=tokio::time::sleep(std::time::Duration::from_secs(3))=>{},_=tokio::signal::ctrl_c()=>break}
    }
    Ok(())
}
