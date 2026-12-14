//! Explicit register actions. Plain record edits never dispatch commands.
use crate::{
    api,
    auth::{self, Auth},
    db,
    error::{ApiError, ApiResult},
    operations, AppState,
};
use axum::{
    extract::{Path, Query, State},
    http::HeaderMap,
    Json,
};
use serde_json::{json, Value};
use uuid::Uuid;

pub async fn tasks(
    State(s): State<AppState>,
    a: Auth,
    Query(filter): Query<crate::page::Filter>,
) -> ApiResult<Json<Value>> {
    let page = filter.validate(50, true, false)?;
    let modules: Vec<_> = api::readable(&s, &a)
        .into_iter()
        .filter(|m| api::module_write_allowed(&s, &a, m).is_ok())
        .collect();
    let (mut tx, revision) = crate::page::snapshot(&s.pool, a.tenant.id).await?;
    let items = sqlx::query_scalar(
        "SELECT jsonb_build_object('id',r.id,'moduleId',r.module_id,'title',r.title,
           'state',e.state,'at',e.occurred_at,'assigned',u.name,'due',e.result->>'due')
         FROM register_events e
         JOIN module_records r ON r.tenant_id=e.tenant_id AND r.id=e.record_id
         LEFT JOIN app_users u ON u.tenant_id=e.tenant_id AND u.id=(e.result->>'assigned')::uuid
         WHERE e.tenant_id=$1 AND r.module_id=ANY($2) AND e.work_id IS NULL
           AND NOT EXISTS (SELECT FROM register_events n
             WHERE n.tenant_id=e.tenant_id AND n.record_id=e.record_id AND n.step>e.step)
           AND EXISTS (SELECT FROM register_steps() s WHERE s.module=r.module_id
             AND s.prior=e.state AND $3=ANY(string_to_array(s.roles,' ')))
           AND (e.action<>'submitWitness' OR u.id=$4)
           AND ($5='' OR strpos(lower(concat_ws(' ',r.title,u.name,r.module_id)),lower($5))>0)
         ORDER BY (u.id=$4) DESC NULLS LAST,(e.result->>'due')::timestamptz NULLS LAST,
           e.occurred_at,r.id LIMIT $6 OFFSET $7",
    )
    .bind(a.tenant.id)
    .bind(modules)
    .bind(&a.user.role)
    .bind(a.user.id)
    .bind(&page.q)
    .bind(page.limit + 1)
    .bind(page.offset)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(page.result(items, revision))
}

pub async fn view(
    State(s): State<AppState>,
    a: Auth,
    Path((module, id)): Path<(String, Uuid)>,
) -> ApiResult<Json<Value>> {
    api::module_read_allowed(&s, &a, &module)?;
    let mut tx = db::tenant_tx(&s.pool, a.tenant.id).await?;
    let mut v: Value = sqlx::query_scalar("SELECT register_view($1,$2,$3,$4)")
        .bind(a.tenant.id)
        .bind(a.user.id)
        .bind(&module)
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    if api::module_write_allowed(&s, &a, &module).is_err() {
        v["actions"] = json!([]);
    }
    tx.commit().await?;
    Ok(Json(v))
}

fn validate(body: &Value) -> ApiResult<String> {
    let action = api::str_field(body, "action", true, 48)?;
    let mut allowed = vec!["version", "step", "action"];
    if action == "cashClose" {
        allowed.extend(["branch", "day", "opening", "note"]);
        api::uuid_field(body, "branch")?;
        api::str_field(body, "day", true, 10)?;
        api::str_field(body, "opening", true, 16)?;
    } else if body.get("command").is_some() {
        allowed.push("command");
    } else {
        allowed.push("note");
        if action == "schedule" {
            allowed.push("taskKind");
            api::str_field(body, "taskKind", true, 32)?;
        }
    }
    api::fields(body, &allowed)?;
    api::ver(body)?;
    if body["step"].as_u64().is_none_or(|n| n > i32::MAX as u64) {
        return Err(ApiError::invalid(
            "step",
            "INVALID_STEP",
            "Refresh the register before continuing.",
        ));
    }
    if let Some(command) = body.get("command") {
        if command.get("move").is_some() {
            return Err(ApiError::bad("Use the creation form."));
        }
        operations::validate_command(command)?;
    } else {
        api::str_field(body, "note", true, 600)?;
    }
    Ok(action)
}

pub async fn execute(
    State(s): State<AppState>,
    a: Auth,
    Path((module, id)): Path<(String, Uuid)>,
    headers: HeaderMap,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    api::module_write_allowed(&s, &a, &module)?;
    let action = validate(&body)?;
    let tenant = a.tenant.id;
    let mut tx = db::tenant_tx(&s.pool, tenant).await?;
    let (key, replay) = db::command_start(
        &mut tx,
        &a,
        &headers,
        &format!("register.{module}.{id}"),
        &body,
    )
    .await?;
    if let Some(v) = replay {
        tx.commit().await?;
        return Ok(Json(v));
    }
    let secret = matches!(action.as_str(), "invite" | "share").then(auth::random_token);
    let request = a.request_id.ok_or_else(ApiError::internal)?;
    sqlx::query("SELECT set_config('app.request_id',$1,true),set_config('app.actor_id',$2,true),set_config('app.share_hash',$3,true)")
 .bind(request.to_string()).bind(a.user.id.to_string()).bind(secret.as_deref().map(auth::hash).unwrap_or_default())
 .execute(&mut *tx).await?;
    let mut result: Value = sqlx::query_scalar("SELECT register_command($1,$2,$3,$4,$5)")
        .bind(tenant)
        .bind(a.user.id)
        .bind(&module)
        .bind(id)
        .bind(&body)
        .fetch_one(&mut *tx)
        .await?;
    let target = serde_json::from_value::<Uuid>(result["id"].clone())?;
    db::record_change(
        &mut tx,
        &a,
        "register.executed",
        &module,
        id,
        &format!("{action} · {target}"),
    )
    .await?;
    if target != id {
        db::record_change(
            &mut tx,
            &a,
            "register.linked",
            &action,
            target,
            &format!("Source register {module} · {id}"),
        )
        .await?;
    }
    db::command_finish(&mut tx, tenant, key, &result).await?;
    tx.commit().await?;
    // As for work/share and access/invite, never persist a bearer code in receipts.
    if let Some(code) = secret {
        result["code"] = json!(if action == "share" {
            format!("{tenant}.{code}")
        } else {
            code
        });
    }
    Ok(Json(result))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_new_work_or_explicit_decisions() {
        let mut b = json!({"version":1,"step":0,"action":"invoice","command":{"fields":{}}});
        assert!(validate(&b).is_ok());
        b["command"] = json!({"move":"issued","id":Uuid::new_v4(),"version":1});
        assert!(validate(&b).is_err());
        assert!(validate(&json!({"version":1,"step":0,"action":"admit","note":"  "})).is_err());
        assert!(validate(
            &json!({"version":1,"step":0,"action":"admit","note":"ok","tenant":"other"})
        )
        .is_err());
        assert!(validate(&json!({"version":1,"step":0,"action":"admit","note":"ok"})).is_ok());
    }
}
