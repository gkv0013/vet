use crate::{
    api::{fields, str_field, uuid_field, ver},
    auth::{self, Auth},
    db, domain,
    error::{ApiError, ApiResult},
    page, AppState,
};
use argon2::{password_hash::SaltString, Argon2, PasswordHash, PasswordHasher, PasswordVerifier};
use axum::{
    extract::{Query, State},
    http::HeaderMap,
    response::Response,
    Json,
};
use chrono::Utc;
use ring::hmac;
use serde_json::{json, Value};
use subtle::ConstantTimeEq;
use uuid::Uuid;

pub fn gateway(headers: &HeaderMap, name: &str) -> ApiResult<()> {
    let expected = std::env::var(name).unwrap_or_default();
    let actual = headers
        .get("authorization")
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.strip_prefix("Bearer "))
        .unwrap_or("");
    if expected.len() < 32 || !bool::from(actual.as_bytes().ct_eq(expected.as_bytes())) {
        return Err(ApiError::forbidden());
    }
    Ok(())
}

// The per-user seed requires the independent deployment key and a fresh enrolment nonce.
fn seed(id: Uuid, nonce: Uuid) -> ApiResult<hmac::Tag> {
    let key = std::env::var("VET_MFA_KEY").unwrap_or_default();
    if key.len() < 32 {
        return Err(ApiError::collision(
            "FACTOR_NOT_CONFIGURED",
            "otp",
            "Configure the clinic authenticator key first.",
        ));
    }
    Ok(hmac::sign(
        &hmac::Key::new(hmac::HMAC_SHA256, key.as_bytes()),
        format!("vet-totp-v1:{id}:{nonce}").as_bytes(),
    ))
}
fn base32(bytes: &[u8]) -> String {
    let alphabet = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    let mut encoded = String::new();
    let (mut buffer, mut bits) = (0u16, 0);
    for b in bytes {
        buffer = (buffer << 8) | u16::from(*b);
        bits += 8;
        while bits >= 5 {
            bits -= 5;
            encoded.push(alphabet[((buffer >> bits) & 31) as usize] as char);
        }
    }
    if bits > 0 {
        encoded.push(alphabet[((buffer << (5 - bits)) & 31) as usize] as char);
    }
    encoded
}
fn totp(secret: &[u8], step: i64) -> u32 {
    let mac = hmac::sign(
        &hmac::Key::new(hmac::HMAC_SHA256, secret),
        &step.to_be_bytes(),
    );
    let d = mac.as_ref();
    let i = (d[31] & 15) as usize;
    u32::from_be_bytes([d[i] & 127, d[i + 1], d[i + 2], d[i + 3]])
}
pub fn verify_factor(id: Uuid, nonce: Uuid, code: &str, last: Option<i64>) -> ApiResult<i64> {
    let key = seed(id, nonce)?;
    let now = Utc::now().timestamp() / 30;
    for step in [now, now - 1, now + 1] {
        let expected = format!("{:06}", totp(key.as_ref(), step) % 1_000_000);
        if bool::from(expected.as_bytes().ct_eq(code.as_bytes())) && last.is_none_or(|v| step > v) {
            return Ok(step);
        }
    }
    Err(ApiError::invalid(
        "otp",
        "FACTOR_REQUIRED",
        "Enter a fresh six-digit authenticator code.",
    ))
}

pub async fn consume_factor(
    tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    id: Uuid,
    nonce: Uuid,
    code: &str,
    step: Option<i64>,
) -> ApiResult<()> {
    // Caller holds the user row lock. Consume a backup and revoke old sessions atomically.
    if code.len() == 32 && code.bytes().all(|b| b.is_ascii_hexdigit()) {
        let updated = sqlx::query("UPDATE app_users SET recovery_hashes=array_remove(recovery_hashes,$2),account_version=account_version+1 WHERE id=$1 AND mfa_nonce=$3 AND $2=ANY(recovery_hashes)")
            .bind(id).bind(auth::hash(&code.to_lowercase())).bind(nonce).execute(&mut **tx).await?;
        if updated.rows_affected() != 1 {
            return Err(ApiError::unauthenticated());
        }
        sqlx::query("DELETE FROM sessions WHERE user_id=$1")
            .bind(id)
            .execute(&mut **tx)
            .await?;
    } else {
        let current = verify_factor(id, nonce, code, step)?;
        sqlx::query("UPDATE app_users SET mfa_step=$2 WHERE id=$1")
            .bind(id)
            .bind(current)
            .execute(&mut **tx)
            .await?;
    }
    Ok(())
}

pub async fn factor(
    State(s): State<AppState>,
    a: Auth,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    if a.user.federated {
        return Err(ApiError::forbidden());
    }
    let action = str_field(&body, "action", true, 20)?;
    let id = a.user.id;
    let t = a.tenant.id;
    let mut tx = db::tenant_tx(&s.pool, t).await?;
    match action.as_str() {
        "begin" => {
            fields(&body, &["action", "password", "otp"])?;
            let password = body["password"]
                .as_str()
                .filter(|v| !v.is_empty() && v.len() <= 512)
                .ok_or_else(ApiError::forbidden)?
                .to_owned();
            let (hash, active, last): (String, Option<Uuid>, Option<i64>) = sqlx::query_as(
                "SELECT password_hash,mfa_nonce,mfa_step FROM app_users WHERE id=$1 AND active AND oidc_subject IS NULL FOR UPDATE",
            )
            .bind(id)
            .fetch_optional(&mut *tx)
            .await?
            .ok_or_else(ApiError::forbidden)?;
            let _permit = s
                .password_slots
                .acquire()
                .await
                .map_err(|_| ApiError::internal())?;
            let valid = tokio::task::spawn_blocking(move || {
                PasswordHash::new(&hash).ok().is_some_and(|p| {
                    Argon2::default()
                        .verify_password(password.as_bytes(), &p)
                        .is_ok()
                })
            })
            .await
            .unwrap_or(false);
            if !valid {
                return Err(ApiError::forbidden());
            }
            if let Some(n) = active {
                // A replacement requires a fresh authenticator code or another offline code.
                let code = str_field(&body, "otp", true, 32)?;
                if code.len() == 32 {
                    let update=sqlx::query("UPDATE app_users SET recovery_hashes=array_remove(recovery_hashes,$2) WHERE id=$1 AND $2=ANY(recovery_hashes)")
                        .bind(id).bind(auth::hash(&code.to_lowercase())).execute(&mut *tx).await?;
                    if update.rows_affected() != 1 {
                        return Err(ApiError::forbidden());
                    }
                } else {
                    consume_factor(&mut tx, id, n, &code, last).await?;
                }
            }
            let nonce = Uuid::new_v4();
            let secret = base32(seed(id, nonce)?.as_ref());
            let updated=sqlx::query("UPDATE app_users SET pending_factor=$2,pending_until=now()+interval '10 minutes' WHERE id=$1 AND active").bind(id).bind(nonce).execute(&mut *tx).await?;
            if updated.rows_affected() == 0 {
                return Err(ApiError::forbidden());
            }
            tx.commit().await?;
            Ok(Json(
                json!({"secret":secret,"algorithm":"SHA256","digits":6,"period":30}),
            ))
        }
        "confirm" => {
            fields(&body, &["action", "otp"])?;
            let nonce:Uuid=sqlx::query_scalar("SELECT pending_factor FROM app_users WHERE id=$1 AND pending_until>now() AND active FOR UPDATE").bind(id).fetch_optional(&mut *tx).await?.ok_or_else(||ApiError::collision("FACTOR_EXPIRED","otp","Restart authenticator enrolment."))?;
            let step = verify_factor(id, nonce, &str_field(&body, "otp", true, 6)?, None)?;
            let codes: Vec<_> = (0..8)
                .map(|_| Uuid::new_v4().simple().to_string())
                .collect();
            let hashes: Vec<_> = codes.iter().map(|c| auth::hash(c)).collect();
            sqlx::query("UPDATE app_users SET mfa_nonce=$2,mfa_step=$3,recovery_hashes=$4,pending_factor=NULL,pending_until=NULL,account_version=account_version+1 WHERE id=$1").bind(id).bind(nonce).bind(step).bind(hashes).execute(&mut *tx).await?;
            sqlx::query("DELETE FROM sessions WHERE user_id=$1 AND token_hash<>$2")
                .bind(id)
                .bind(&a.session_hash)
                .execute(&mut *tx)
                .await?;
            db::record_change(
                &mut tx,
                &a,
                "access.mfa_enabled",
                "user",
                id,
                "Authenticator confirmed",
            )
            .await?;
            tx.commit().await?;
            Ok(Json(json!({"mfa":true,"recoveryCodes":codes})))
        }
        _ => Err(ApiError::invalid(
            "action",
            "INVALID_ACTION",
            "Choose a factor action.",
        )),
    }
}

pub async fn staff(
    State(s): State<AppState>,
    a: Auth,
    Query(filter): Query<page::Filter>,
) -> ApiResult<Json<Value>> {
    a.require(&["admin"])?;
    let p = filter.validate(25, true, false)?;
    let (mut tx, revision) = page::snapshot(&s.pool, a.tenant.id).await?;
    let rows=sqlx::query_scalar("SELECT jsonb_build_object('id',u.id,'name',u.name,'email',u.email,'role',u.role,'active',u.active,'branch',desk_branch,
      'version',account_version,'mfa',mfa_nonce IS NOT NULL,'federated',oidc_subject IS NOT NULL,'invited',invite_hash IS NOT NULL,'canReinvite',password_hash='!' AND oidc_subject IS NULL,
      'sessions',(SELECT count(*) FROM sessions s WHERE s.user_id=u.id AND s.expires_at>now()))
      FROM app_users u WHERE tenant_id=$1 AND strpos(lower(u.name||' '||u.email),lower($2))>0 ORDER BY lower(name),id LIMIT $3 OFFSET $4")
      .bind(a.tenant.id).bind(p.q.clone()).bind(p.limit+1).bind(p.offset).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(p.result(rows, revision))
}

pub async fn manage(
    State(s): State<AppState>,
    a: Auth,
    headers: HeaderMap,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    a.require(&["admin"])?;
    let t = a.tenant.id;
    let action = str_field(&body, "action", true, 24)?;
    let mut tx = db::tenant_tx(&s.pool, t).await?;
    let (key, old) = db::command_start(&mut tx, &a, &headers, "access.manage", &body).await?;
    if let Some(v) = old {
        tx.commit().await?;
        return Ok(Json(v));
    }
    sqlx::query("SELECT clinic_lock($1)")
        .bind(t)
        .execute(&mut *tx)
        .await?;
    let id;
    let mut code = None;
    let event = match action.as_str() {
        "invite" => {
            fields(
                &body,
                &["action", "name", "email", "role", "branch", "subject"],
            )?;
            let name = str_field(&body, "name", true, 110)?;
            let email = str_field(&body, "email", true, 200)?.to_lowercase();
            if !email.split_once('@').is_some_and(|(user, host)| {
                !user.is_empty() && host.contains('.') && !host.contains('@')
            }) || email.chars().any(char::is_whitespace)
            {
                return Err(ApiError::invalid(
                    "email",
                    "INVALID_EMAIL",
                    "Enter a valid staff email.",
                ));
            }
            let role = str_field(&body, "role", true, 24)?;
            domain::one_of(
                &role,
                &["vet", "nurse", "reception", "billing", "inventory"],
                "role",
            )?;
            let branch = body
                .get("branch")
                .map(|_| uuid_field(&body, "branch"))
                .transpose()?;
            if let Some(b) = branch {
                let valid: bool = sqlx::query_scalar("SELECT clinic_currency($1,$2) IS NOT NULL")
                    .bind(t)
                    .bind(b)
                    .fetch_one(&mut *tx)
                    .await?;
                if !valid {
                    return Err(ApiError::invalid(
                        "branch",
                        "INVALID_BRANCH",
                        "Choose a branch in this clinic.",
                    ));
                }
            }
            let subject = str_field(&body, "subject", false, 255)?;
            if subject.is_empty() {
                code = Some(auth::random_token());
            } else if std::env::var("VET_SSO_KEY").unwrap_or_default().len() < 32 {
                return Err(ApiError::collision(
                    "SSO_DISABLED",
                    "subject",
                    "Configure the identity gateway first.",
                ));
            }
            id = Uuid::new_v4();
            sqlx::query("INSERT INTO app_users(id,tenant_id,name,email,role,desk_branch,password_hash,active,oidc_subject,invite_hash,invite_until)
           VALUES($1,$2,$3,$4,$5,$6,'!', $7,NULLIF($8,''),$9,CASE WHEN $7 THEN NULL ELSE now()+interval '24 hours' END)")
        .bind(id).bind(t).bind(name).bind(email).bind(role).bind(branch).bind(code.is_none()).bind(subject)
        .bind(code.as_deref().map(auth::hash)).execute(&mut *tx).await?;
            "access.provisioned"
        }
        "disable" | "enable" | "revoke" | "reinvite" => {
            fields(&body, &["action", "id", "version"])?;
            id = uuid_field(&body, "id")?;
            if id == a.user.id {
                return Err(ApiError::forbidden());
            }
            if action == "reinvite" {
                code = Some(auth::random_token())
            }
            let res=sqlx::query("UPDATE app_users SET account_version=account_version+1,active=CASE $4 WHEN 'disable' THEN false WHEN 'enable' THEN true ELSE active END,
        invite_hash=CASE WHEN $4='disable' THEN NULL WHEN $4='reinvite' THEN $5 ELSE invite_hash END,
        invite_until=CASE WHEN $4='reinvite' THEN now()+interval '24 hours' ELSE invite_until END,pending_factor=NULL,pending_until=NULL
        WHERE tenant_id=$1 AND id=$2 AND account_version=$3 AND role<>'admin'
          AND ($4<>'reinvite' OR (password_hash='!' AND oidc_subject IS NULL AND NOT active))
          AND ($4<>'enable' OR password_hash<>'!' OR oidc_subject IS NOT NULL)")
        .bind(t).bind(id).bind(ver(&body)?).bind(&action).bind(code.as_deref().map(auth::hash)).execute(&mut *tx).await?;
            if res.rows_affected() == 0 {
                return Err(ApiError::collision(
                    "ACCOUNT_CHANGED",
                    "version",
                    "Reload the account and check its status.",
                ));
            }
            sqlx::query("DELETE FROM sessions WHERE user_id=$1")
                .bind(id)
                .execute(&mut *tx)
                .await?;
            match action.as_str() {
                "enable" => "access.enabled",
                "revoke" => "access.revoked",
                "reinvite" => "access.reinvited",
                _ => "access.disabled",
            }
        }
        _ => {
            return Err(ApiError::invalid(
                "action",
                "INVALID_ACTION",
                "Select a staff action.",
            ))
        }
    };
    db::record_change(&mut tx, &a, event, "user", id, "Staff access updated").await?;
    let mut response = json!({"id":id,"event":event});
    db::command_finish(&mut tx, t, key, &response).await?;
    tx.commit().await?;
    if let Some(v) = code {
        response["code"] = json!(v)
    }
    Ok(Json(response))
}

pub async fn activate(
    State(s): State<AppState>,
    Json(body): Json<Value>,
) -> ApiResult<Json<Value>> {
    fields(&body, &["code", "password"])?;
    let code = auth::hash(&str_field(&body, "code", true, 100)?);
    let password = body["password"]
        .as_str()
        .filter(|p| (12..=128).contains(&p.chars().count()) && p.trim() == *p)
        .ok_or_else(|| {
            ApiError::invalid(
                "password",
                "INVALID_PASSWORD",
                "Enter 12 to 128 characters without outer spaces.",
            )
        })?
        .to_owned();
    let id: Uuid = sqlx::query_scalar(
        "SELECT id FROM app_users WHERE invite_hash=$1 AND invite_until>now() AND NOT active",
    )
    .bind(&code)
    .fetch_optional(&s.pool)
    .await?
    .ok_or_else(ApiError::missing)?;
    let _permit = s
        .password_slots
        .acquire()
        .await
        .map_err(|_| ApiError::internal())?;
    let hash = tokio::task::spawn_blocking(move || {
        Argon2::default()
            .hash_password(
                password.as_bytes(),
                &SaltString::generate(&mut rand::rngs::OsRng),
            )
            .map(|v| v.to_string())
    })
    .await
    .map_err(|_| ApiError::internal())?
    .map_err(|_| ApiError::internal())?;
    let mut tx = s.pool.begin().await?;
    let t:Uuid=sqlx::query_scalar("UPDATE app_users SET active=true,password_hash=$3,invite_hash=NULL,invite_until=NULL,account_version=account_version+1 WHERE id=$1 AND invite_hash=$2 AND invite_until>now() AND NOT active RETURNING tenant_id")
        .bind(id).bind(code).bind(hash).fetch_optional(&mut *tx).await?.ok_or_else(ApiError::missing)?;
    sqlx::query("SELECT set_config('app.tenant_id',$1,true)")
        .bind(t.to_string())
        .execute(&mut *tx)
        .await?;
    sqlx::query("INSERT INTO audit_events(tenant_id,actor,actor_id,action,entity_type,entity_id,summary) VALUES($1,'Staff activation',$2,'access.activated','user',$3,'Invitation redeemed')").bind(t).bind(id).bind(id.to_string()).execute(&mut *tx).await?;
    tx.commit().await?;
    Ok(Json(json!({"active":true})))
}

// Only the internal OIDC broker can exchange a validated MFA identity for an application cookie.
pub async fn federated(
    State(s): State<AppState>,
    h: HeaderMap,
    Json(body): Json<Value>,
) -> ApiResult<Response> {
    gateway(&h, "VET_SSO_KEY")?;
    fields(&body, &["tenant", "subject", "email"])?;
    let mut tx = s.pool.begin().await?;
    let id:Uuid=sqlx::query_scalar("SELECT u.id FROM app_users u JOIN tenants t ON t.id=u.tenant_id WHERE t.code=$1 AND u.oidc_subject=$2 AND u.email=$3 AND u.active FOR UPDATE OF u")
      .bind(str_field(&body,"tenant",true,80)?).bind(str_field(&body,"subject",true,255)?).bind(str_field(&body,"email",true,200)?.to_lowercase())
      .fetch_optional(&mut *tx).await?.ok_or_else(ApiError::forbidden)?;
    auth::issue_session(&s, tx, id).await
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rfc6238_sha256() {
        let secret = b"12345678901234567890123456789012";
        assert_eq!(totp(secret, 59 / 30) % 100_000_000, 46_119_246);
        assert_eq!(base32(b"foobar"), "MZXW6YTBOI");
    }
}
