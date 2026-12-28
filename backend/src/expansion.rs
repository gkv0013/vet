//! Only the explicit branch-aware SQL handlers are callable by scoped sessions.
use crate::{
    api,
    auth::{self, Auth},
    db,
    error::{ApiError, ApiResult},
    AppState,
};
use axum::{
    extract::{Path, State},
    http::HeaderMap,
    Json,
};
use serde_json::{json, Value};
use uuid::Uuid;

fn validate(area: &str, c: &Value) -> ApiResult<(Uuid, String)> {
    if !matches!(
        area,
        "clinical" | "checkout" | "finance" | "office" | "ward" | "supply" | "settlements"
    ) {
        return Err(ApiError::missing());
    }
    if c.get("tenant").is_some() || c.get("actor").is_some() {
        return Err(ApiError::bad(
            "The session identifies the clinic and staff member.",
        ));
    }
    let action = api::str_field(c, "action", true, 48)?;
    if !action
        .bytes()
        .all(|v| v.is_ascii_alphanumeric() || v == b'_')
        || c["action"].as_str() != Some(action.as_str())
    {
        return Err(ApiError::bad("Choose an operation."));
    }
    Ok((api::uuid_field(c, "branch")?, action))
}

pub async fn query(
    State(s): State<AppState>,
    a: Auth,
    Path(area): Path<String>,
    Json(c): Json<Value>,
) -> ApiResult<Json<Value>> {
    let (b, _) = validate(&area, &c)?;
    let q = api::str_field(&c, "q", false, 120)?;
    let skip = match c.get("offset") {
        None => 0,
        Some(v) => v.as_i64().ok_or_else(|| ApiError::bad("Invalid offset."))?,
    };
    if !(0..=1_000_000).contains(&skip) {
        return Err(ApiError::bad("Invalid offset."));
    }
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    sqlx::query("SELECT set_config('app.actor_id',$1,true),set_config('app.request_id',$2,true)")
        .bind(a.user.id.to_string())
        .bind(a.request_id.ok_or_else(ApiError::internal)?.to_string())
        .execute(&mut *tx)
        .await?;
    let mut rows: Vec<Value> = sqlx::query_scalar(
        "SELECT item FROM expansion_rows($1,$2,$3,$4,$5) item
  WHERE $6='' OR strpos(lower(item::text),lower($6))>0 LIMIT 51 OFFSET $7",
    )
    .bind(a.tenant.id)
    .bind(b)
    .bind(a.user.id)
    .bind(&area)
    .bind(&c)
    .bind(q)
    .bind(skip)
    .fetch_all(&mut *tx)
    .await?;
    // A quote may simulate the actual posting. Never retain writes from a query.
    tx.rollback().await?;
    let more = rows.len() > 50;
    rows.truncate(50);
    Ok(Json(json!({"items":rows,"more":more})))
}

pub async fn command(
    State(s): State<AppState>,
    a: Auth,
    Path(area): Path<String>,
    h: HeaderMap,
    Json(c): Json<Value>,
) -> ApiResult<Json<Value>> {
    let (b, op) = validate(&area, &c)?;
    let t = a.tenant.id;
    if area == "settlements"
        && matches!(op.as_str(), "queueClaim" | "queuePayout")
        && crate::connectors::scope("SETTLEMENT")? != (t, b)
    {
        return Err(ApiError::forbidden());
    }
    if area == "checkout" && op == "terminal" && crate::connectors::scope("TERMINAL")? != (t, b) {
        return Err(ApiError::forbidden());
    }
    let mut tx = db::tenant_tx(&s.pool, t).await?;
    let event = format!("clinic.{area}");
    // Re-check branch grants before reading a previous receipt.
    sqlx::query("SELECT desk_guard($1,$2,$3)")
        .bind(t)
        .bind(b)
        .bind(a.user.id)
        .execute(&mut *tx)
        .await?;
    let (key, replay) = db::command_start(&mut tx, &a, &h, &event, &c).await?;
    if let Some(receipt) = replay {
        tx.commit().await?;
        return Ok(Json(receipt));
    }
    let secret = (area == "office" && op == "portal").then(auth::random_token);
    sqlx::query("SELECT set_config('app.actor_id',$1,true),set_config('app.request_id',$2,true),set_config('app.portal_digest',$3,true)")
 .bind(a.user.id.to_string()).bind(a.request_id.ok_or_else(ApiError::internal)?.to_string())
 .bind(secret.as_deref().map(auth::hash).unwrap_or_default()).execute(&mut *tx).await?;
    let mut result: Value = sqlx::query_scalar("SELECT expansion_command($1,$2,$3,$4,$5)")
        .bind(t)
        .bind(b)
        .bind(a.user.id)
        .bind(&area)
        .bind(&c)
        .fetch_one(&mut *tx)
        .await?;
    let id = api::uuid_field(&result, "id")?;
    db::record_change(&mut tx, &a, &event, &op, id, &format!("{op} · {b}")).await?;
    db::command_finish(&mut tx, t, key, &result).await?;
    tx.commit().await?;
    if let Some(token) = secret {
        result["code"] = json!(format!("{t}.{token}"));
    }
    Ok(Json(result))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_scoped_handlers() {
        let c = json!({"action":"list","branch":Uuid::new_v4()});
        assert!(validate("office", &c).is_ok());
        assert!(validate("operations", &c).is_err());
        assert!(validate("clinical", &json!({"action":"list"})).is_err());
        let mut spoofed = c;
        spoofed["actor"] = json!(Uuid::new_v4());
        assert!(validate("office", &spoofed).is_err());
    }
}
