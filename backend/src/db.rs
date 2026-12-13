use crate::{
    auth::{self, Auth},
    error::{ApiError, ApiResult},
};
use axum::http::HeaderMap;
use serde_json::{json, Value};
use sqlx::{PgPool, Postgres, Transaction};
use uuid::Uuid;

pub async fn tenant_tx(pool: &PgPool, tenant: Uuid) -> ApiResult<Transaction<'_, Postgres>> {
    let mut tx = pool.begin().await?;
    set_tenant(&mut tx, tenant).await?;
    Ok(tx)
}
pub async fn set_tenant(tx: &mut Transaction<'_, Postgres>, tenant: Uuid) -> ApiResult<()> {
    sqlx::query("SELECT set_config('app.tenant_id',$1,true)")
        .bind(tenant.to_string())
        .execute(&mut **tx)
        .await?;
    Ok(())
}
pub async fn command_start(
    tx: &mut Transaction<'_, Postgres>,
    auth: &Auth,
    headers: &HeaderMap,
    operation: &str,
    body: &Value,
) -> ApiResult<(Uuid, Option<Value>)> {
    let key = headers
        .get("idempotency-key")
        .and_then(|v| v.to_str().ok())
        .and_then(|s| Uuid::parse_str(s).ok())
        .ok_or_else(|| {
            ApiError::invalid(
                "Idempotency-Key",
                "INVALID_IDEMPOTENCY_KEY",
                "A UUID Idempotency-Key is required for this action.",
            )
        })?;
    let hash = auth::hash(&format!("{}:{}", auth.user.id, body));
    let inserted=sqlx::query("INSERT INTO command_receipts(tenant_id,key,operation,request_hash) VALUES($1,$2,$3,$4) ON CONFLICT DO NOTHING")
  .bind(auth.tenant.id).bind(key).bind(operation).bind(&hash).execute(&mut **tx).await?.rows_affected();
    if inserted == 0 {
        let (old_operation,old_hash,response):(String,String,Option<Value>)=sqlx::query_as("SELECT operation,request_hash,response FROM command_receipts WHERE tenant_id=$1 AND key=$2 FOR UPDATE")
   .bind(auth.tenant.id).bind(key).fetch_one(&mut **tx).await?;
        if old_operation != operation || old_hash != hash {
            return Err(ApiError::collision(
                "IDEMPOTENCY_KEY_REUSED",
                "Idempotency-Key",
                "This idempotency key was already used for a different request.",
            ));
        }
        if response.is_none() {
            return Err(ApiError::collision(
                "REQUEST_PENDING",
                "Idempotency-Key",
                "The original request is still being processed.",
            ));
        }
        return Ok((key, response));
    }
    Ok((key, None))
}
pub async fn command_finish(
    tx: &mut Transaction<'_, Postgres>,
    tenant: Uuid,
    key: Uuid,
    response: &Value,
) -> ApiResult<()> {
    sqlx::query("UPDATE command_receipts SET response=$3 WHERE tenant_id=$1 AND key=$2")
        .bind(tenant)
        .bind(key)
        .bind(response)
        .execute(&mut **tx)
        .await?;
    Ok(())
}
pub async fn record_change(
    tx: &mut Transaction<'_, Postgres>,
    auth: &Auth,
    action: &str,
    kind: &str,
    id: impl ToString,
    summary: &str,
) -> ApiResult<()> {
    let id = id.to_string();
    sqlx::query("INSERT INTO audit_events(tenant_id,actor,action,entity_type,entity_id,summary,actor_id,request_id) VALUES($1,$2,$3,$4,$5,$6,$7,$8)")
  .bind(auth.tenant.id).bind(&auth.user.name).bind(action).bind(kind).bind(&id).bind(summary).bind(auth.user.id).bind(auth.request_id).execute(&mut **tx).await?;
    sqlx::query("INSERT INTO outbox(tenant_id,event_type,payload) VALUES($1,$2,$3)")
        .bind(auth.tenant.id)
        .bind(action)
        .bind(json!({"entityType":kind,"entityId":id}))
        .execute(&mut **tx)
        .await?;
    sqlx::query("SELECT pg_notify('vet_changes',$1)")
        .bind(auth.tenant.id.to_string())
        .execute(&mut **tx)
        .await?;
    Ok(())
}
pub async fn admission(
    tx: &mut Transaction<'_, Postgres>,
    tenant: Uuid,
    id: Uuid,
) -> ApiResult<Value> {
    Ok(
        sqlx::query_scalar("SELECT d.document || jsonb_build_object('visitId',a.visit_id) FROM admission_documents d JOIN admissions a USING(tenant_id,id) WHERE a.tenant_id=$1 AND a.id=$2")
            .bind(tenant)
            .bind(id)
            .fetch_one(&mut **tx)
            .await?,
    )
}
pub async fn lock_admission(
    tx: &mut Transaction<'_, Postgres>,
    tenant: Uuid,
    id: Uuid,
) -> ApiResult<(i64, bool)> {
    Ok(sqlx::query_as("SELECT version,discharged_at IS NOT NULL FROM admissions WHERE tenant_id=$1 AND id=$2 FOR UPDATE").bind(tenant).bind(id).fetch_one(&mut **tx).await?)
}
pub async fn active_admission(
    tx: &mut Transaction<'_, Postgres>,
    tenant: Uuid,
    id: Uuid,
) -> ApiResult<i64> {
    let (version, discharged) = lock_admission(tx, tenant, id).await?;
    if discharged {
        return Err(ApiError::collision(
            "ALREADY_DISCHARGED",
            "",
            "This patient has already departed. Use the follow-up workflow.",
        ));
    }
    Ok(version)
}
pub async fn resolve_staff(
    tx: &mut Transaction<'_, Postgres>,
    tenant: Uuid,
    input: &str,
    roles: &[&str],
    allow_empty: bool,
) -> ApiResult<String> {
    let input = input.trim();
    if input.is_empty() && allow_empty {
        return Ok(String::new());
    }
    Ok(resolve_staff_identity(tx, tenant, input, roles).await?.1)
}
pub async fn resolve_staff_identity(
    tx: &mut Transaction<'_, Postgres>,
    tenant: Uuid,
    input: &str,
    roles: &[&str],
) -> ApiResult<(Uuid, String)> {
    let rows:Vec<(Uuid,String,String)>=sqlx::query_as("SELECT id,name,role FROM app_users WHERE tenant_id=$1 AND active=true AND (id::text=$2 OR lower(name)=lower($2) OR lower(email)=lower($2)) LIMIT 2")
  .bind(tenant).bind(input).fetch_all(&mut **tx).await?;
    if rows.len() != 1 || !roles.contains(&rows[0].2.as_str()) {
        return Err(ApiError::invalid(
            "staff",
            "INVALID_STAFF",
            "Choose an active staff member in this clinic with the appropriate role.",
        ));
    }
    Ok((rows[0].0, rows[0].1.clone()))
}
