//! One-time offer/answer exchange. No media or recording travels via the API.
use crate::{
    api::{fields, str_field, uuid_field},
    auth::{self, Auth},
    db,
    error::{ApiError, ApiResult},
    AppState,
};
use axum::{extract::State, http::HeaderMap, Json};
use base64::{engine::general_purpose::STANDARD, Engine};
use ring::hmac;
use serde_json::{json, Value};
use uuid::Uuid;

// The shared TURN secret stays on the server. Each peer receives a short-lived
// username and credential after its room authorization has succeeded.
fn relay_config(urls: &str, secret: &str, relay_only: bool, now: i64) -> ApiResult<Value> {
    if urls.is_empty() && secret.is_empty() && !relay_only {
        return Ok(json!({"iceServers": []}));
    }
    let servers: Vec<_> = urls.split(',').map(str::trim).collect();
    if secret.trim().len() < 32
        || servers.len() > 6
        || servers.iter().any(|url| {
            let address = url
                .strip_prefix("turn:")
                .or_else(|| url.strip_prefix("turns:"));
            address.is_none_or(|s| {
                s.is_empty() || s.contains(['@', '/', '#']) || s.chars().any(char::is_whitespace)
            })
        })
    {
        return Err(ApiError::internal());
    }
    let username = format!("{}:{}", now + 3600, Uuid::new_v4());
    let key = hmac::Key::new(hmac::HMAC_SHA1_FOR_LEGACY_USE_ONLY, secret.as_bytes());
    let credential = STANDARD.encode(hmac::sign(&key, username.as_bytes()).as_ref());
    Ok(
        json!({"iceServers":[{"urls":servers, "username":username, "credential":credential}],
      "iceTransportPolicy":if relay_only {"relay"} else {"all"}}),
    )
}

fn ice() -> ApiResult<Value> {
    let value = |key| std::env::var(key).unwrap_or_default();
    relay_config(
        &value("VET_TURN_URLS"),
        &value("VET_TURN_SECRET"),
        value("VET_TURN_RELAY_ONLY") == "true",
        chrono::Utc::now().timestamp(),
    )
}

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
        "ice" => {
            fields(&body, &["action", "id"])?;
            sqlx::query(
                "SELECT id FROM clinic_entries WHERE tenant_id=$1 AND id=$2 AND provider=$3
                AND kind='video' AND state IN ('planned','active') AND patient IS NOT NULL",
            )
            .bind(t)
            .bind(id)
            .bind(u)
            .fetch_one(&mut *tx)
            .await?;
            ice()?
        }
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
            json!({"sdp":sdp,"ice":ice()?})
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

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn relay_credentials_are_temporary_and_fail_closed() {
        let secret = "test".repeat(10);
        assert_eq!(
            relay_config("", "", false, 0).unwrap(),
            json!({"iceServers":[]})
        );
        assert!(relay_config("", "", true, 0).is_err());
        assert!(relay_config("turn:user@host", &secret, false, 0).is_err());
        let config =
            relay_config("turns:relay.invalid:5349?transport=tcp", &secret, true, 100).unwrap();
        assert_eq!(config["iceTransportPolicy"], "relay");
        let server = &config["iceServers"][0];
        let user = server["username"].as_str().unwrap();
        assert!(user.starts_with("3700:"));
        assert!(!config.to_string().contains(&secret));
        let key = hmac::Key::new(hmac::HMAC_SHA1_FOR_LEGACY_USE_ONLY, secret.as_bytes());
        hmac::verify(
            &key,
            user.as_bytes(),
            &STANDARD
                .decode(server["credential"].as_str().unwrap())
                .unwrap(),
        )
        .unwrap();
    }
}
