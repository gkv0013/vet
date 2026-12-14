//! One-time offer/answer exchange. No media or recording travels via the API.
use crate::{
    api::{fields, str_field, uuid_field},
    auth::{self, Auth},
    db,
    error::{ApiError, ApiResult},
    AppState,
};
use axum::{extract::State, http::HeaderMap, Json};
use serde_json::{json, Value};
use uuid::Uuid;

fn description(body: &Value) -> ApiResult<&str> {
    body["sdp"]
        .as_str()
        .filter(|s| {
            s.len() <= 48000
                && s.starts_with("v=0\r\n")
                && s.contains("\r\na=fingerprint:")
                && !s.contains('\0')
        })
        .ok_or_else(|| {
            ApiError::invalid(
                "sdp",
                "INVALID_DESCRIPTION",
                "Check the browser connection.",
            )
        })
}

pub async fn host(
    State(state): State<AppState>,
    a: Auth,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["vet"])?;
    let op = str_field(&body, "action", true, 12)?;
    let id = uuid_field(&body, "id")?;
    let (t, u) = (a.tenant.id, a.user.id);
    let mut tx = db::tenant_tx(&state.pool, t).await?;
    sqlx::query("DELETE FROM room_invites WHERE tenant_id=$1 AND expires<=now()")
        .bind(t)
        .execute(&mut *tx)
        .await?;
    let answer = match op.as_str() {
        "create" => {
            fields(&body, &["action", "id", "sdp"])?;
            let secret = auth::random_token();
            let room:Uuid=sqlx::query_scalar("INSERT INTO room_invites(tenant_id,source,actor,digest,offer)
           SELECT tenant_id,id,provider,$4,$5 FROM clinic_entries WHERE tenant_id=$1 AND id=$2 AND provider=$3
           AND kind='video' AND state IN ('planned','active') AND patient IS NOT NULL
           ON CONFLICT(tenant_id,source) DO UPDATE SET actor=excluded.actor,id=excluded.id,digest=excluded.digest,
           offer=excluded.offer,answer=NULL,expires=excluded.expires RETURNING id")
           .bind(t).bind(id).bind(u).bind(auth::hash(&secret)).bind(description(&body)?).fetch_one(&mut *tx).await?;
            db::record_change(
                &mut tx,
                &a,
                "video.invited",
                "video",
                id,
                "One-time room created",
            )
            .await?;
            json!({"id":room,"code":format!("{t}.{secret}")})
        }
        "poll" => {
            fields(&body, &["action", "id"])?;
            let sdp:Option<String>=sqlx::query_scalar("SELECT answer FROM room_invites WHERE tenant_id=$1 AND actor=$2 AND id=$3 AND expires>now()")
             .bind(t).bind(u).bind(id).fetch_one(&mut *tx).await?;
            json!({"sdp":sdp})
        }
        "close" => {
            fields(&body, &["action", "id"])?;
            sqlx::query("DELETE FROM room_invites WHERE tenant_id=$1 AND actor=$2 AND id=$3")
                .bind(t)
                .bind(u)
                .bind(id)
                .execute(&mut *tx)
                .await?;
            json!({"closed":true})
        }
        _ => {
            return Err(ApiError::invalid(
                "action",
                "INVALID_ACTION",
                "Select a call action.",
            ))
        }
    };
    tx.commit().await?;
    Ok(Json(answer))
}

pub async fn guest(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    auth::verify_origin(&headers)?;
    let code = str_field(&body, "code", true, 101)?;
    let (site, token) = code.split_once('.').ok_or_else(ApiError::missing)?;
    let t = Uuid::parse_str(site).map_err(|_| ApiError::missing())?;
    if token.len() != 64 || !token.bytes().all(|x| x.is_ascii_hexdigit()) {
        return Err(ApiError::missing());
    }
    let mut tx = db::tenant_tx(&state.pool, t).await?;
    let digest = auth::hash(token);
    let result = match body["action"].as_str() {
        Some("offer") => {
            fields(&body, &["action", "code"])?;
            let sdp:String=sqlx::query_scalar("SELECT i.offer FROM room_invites i JOIN app_users u ON u.id=i.actor AND u.tenant_id=i.tenant_id AND u.active
           WHERE i.tenant_id=$1 AND i.digest=$2 AND i.answer IS NULL AND i.expires>now()")
           .bind(t).bind(&digest).fetch_one(&mut *tx).await?;
            json!({"sdp":sdp})
        }
        Some("answer") => {
            fields(&body, &["action", "code", "sdp"])?;
            let _:Uuid=sqlx::query_scalar("UPDATE room_invites SET answer=$3 WHERE tenant_id=$1 AND digest=$2 AND answer IS NULL AND expires>now()
            AND EXISTS(SELECT FROM app_users WHERE tenant_id=$1 AND id=actor AND active) RETURNING id")
           .bind(t).bind(&digest).bind(description(&body)?).fetch_one(&mut *tx).await?;
            json!({"answered":true})
        }
        _ => {
            return Err(ApiError::invalid(
                "action",
                "INVALID_ACTION",
                "Select a call action.",
            ))
        }
    };
    tx.commit().await?;
    Ok(Json(result))
}
