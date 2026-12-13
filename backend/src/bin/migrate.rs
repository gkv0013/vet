//! Administrative one-shot process. Never give its database role to the API.
use sqlx::postgres::PgPoolOptions;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    dotenvy::dotenv().ok();
    tracing_subscriber::fmt().with_target(false).init();
    let url = std::env::var("MIGRATION_DATABASE_URL").or_else(|_| std::env::var("DATABASE_URL"))?;
    let pool = PgPoolOptions::new()
        .max_connections(2)
        .connect(&url)
        .await?;
    sqlx::migrate!().run(&pool).await?;
    if std::env::var("DEMO_MODE").as_deref() == Ok("true") {
        veterinary_workspace::seed::seed(&pool, &std::env::var("DEMO_PASSWORD")?).await?;
        tracing::info!("Demonstration fixture availability verified");
    }
    pool.close().await;
    tracing::info!("Database migrations completed");
    Ok(())
}
