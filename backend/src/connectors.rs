//! Private callbacks. The deployment pins both clinic and branch for each credential.
//! The public nginx listener rejects /api/internal/ paths.
use crate::{
    access::gateway,
    api, db,
    error::{ApiError, ApiResult},
    AppState,
};
use axum::{extract::State, http::HeaderMap, Extension, Json};
use serde_json::{json, Value};
use uuid::Uuid;

fn identifier(key: &str) -> ApiResult<Uuid> {
    std::env::var(key)
        .ok()
        .and_then(|s| Uuid::parse_str(&s).ok())
        .ok_or_else(ApiError::forbidden)
}

pub(crate) fn scope(kind: &str) -> ApiResult<(Uuid, Uuid)> {
    if std::env::var(format!("VET_{kind}_KEY"))
        .unwrap_or_default()
        .trim()
        .len()
        < 32
    {
        return Err(ApiError::forbidden());
    }
    Ok((
        identifier(&format!("VET_{kind}_TENANT"))?,
        identifier(&format!("VET_{kind}_BRANCH"))?,
    ))
}

async fn handle(
    s: &AppState,
    h: &HeaderMap,
    trace: Uuid,
    kind: &str,
    mut c: Value,
) -> ApiResult<Json<Value>> {
    gateway(h, &format!("VET_{kind}_KEY"))?;
    let (t, b) = scope(kind)?;
    if !c.is_object()
        || c.get("tenant").is_some()
        || c.get("branch").is_some()
        || c.get("actor").is_some()
    {
        return Err(ApiError::bad("Supply the provider payload only."));
    }
    let sql = match kind {
        "TERMINAL" => "SELECT checkout_terminal($1,$2,$3,$4)",
        "DISPATCH" => "SELECT office_dispatch($1,$2,$3,$4)",
        "STATEMENT" => {
            let actor = identifier("VET_STATEMENT_ACTOR")?;
            let account = identifier("VET_STATEMENT_ACCOUNT")?;
            let source = api::str_field(&c, "reference", true, 96)?;
            c = json!({"actor":actor,"account":account,"reference":source,"lines":c["lines"]});
            "SELECT office_statement($1,$2,$3,$4)"
        }
        _ => return Err(ApiError::forbidden()),
    };
    let mut tx = db::tenant_tx(&s.pool, t).await?;
    sqlx::query("SELECT set_config('app.request_id',$1,true)")
        .bind(trace.to_string())
        .execute(&mut *tx)
        .await?;
    let response: Value = sqlx::query_scalar(sql)
        .bind(t)
        .bind(b)
        .bind(c)
        .bind(trace)
        .fetch_one(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Json(response))
}

pub async fn terminal(
    State(s): State<AppState>,
    Extension(trace): Extension<Uuid>,
    h: HeaderMap,
    Json(c): Json<Value>,
) -> ApiResult<Json<Value>> {
    handle(&s, &h, trace, "TERMINAL", c).await
}
pub async fn dispatch(
    State(s): State<AppState>,
    Extension(trace): Extension<Uuid>,
    h: HeaderMap,
    Json(c): Json<Value>,
) -> ApiResult<Json<Value>> {
    handle(&s, &h, trace, "DISPATCH", c).await
}
pub async fn statement(
    State(s): State<AppState>,
    Extension(trace): Extension<Uuid>,
    h: HeaderMap,
    Json(c): Json<Value>,
) -> ApiResult<Json<Value>> {
    handle(&s, &h, trace, "STATEMENT", c).await
}
