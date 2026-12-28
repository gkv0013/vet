use crate::{
    db,
    error::{ApiError, ApiResult},
    AppState,
};
use argon2::{Argon2, PasswordHash, PasswordVerifier};
use axum::{
    extract::{FromRequestParts, State},
    http::{request::Parts, HeaderMap, HeaderValue, StatusCode},
    response::{IntoResponse, Response},
    Json,
};
use chrono::{DateTime, Utc};
use rand::RngCore;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use uuid::Uuid;

pub fn random_token() -> String {
    let mut b = [0u8; 32];
    rand::rngs::OsRng.fill_bytes(&mut b);
    hex::encode(b)
}
pub fn hash(value: &str) -> String {
    hex::encode(Sha256::digest(value.as_bytes()))
}
// Browser mutations must originate from the same host. Non-browser clients may
// omit Origin, but still need the session-bound CSRF token for every mutation.
pub fn verify_origin(headers: &HeaderMap) -> ApiResult<()> {
    if headers.get("sec-fetch-site").and_then(|v| v.to_str().ok()) == Some("cross-site") {
        return Err(ApiError::forbidden());
    }
    if let Some(origin) = headers.get("origin") {
        let origin = origin.to_str().map_err(|_| ApiError::forbidden())?;
        let parsed = origin
            .parse::<axum::http::Uri>()
            .map_err(|_| ApiError::forbidden())?;
        let host = headers
            .get("host")
            .and_then(|h| h.to_str().ok())
            .ok_or_else(ApiError::forbidden)?;
        if !matches!(parsed.scheme_str(), Some("http" | "https"))
            || parsed.authority().map(|v| v.as_str()) != Some(host)
        {
            return Err(ApiError::forbidden());
        }
    }
    Ok(())
}
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct User {
    pub id: Uuid,
    pub name: String,
    pub email: String,
    pub role: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub desk_branch: Option<Uuid>,
    pub mfa: bool,
    pub federated: bool,
}
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Tenant {
    pub id: Uuid,
    pub name: String,
    pub code: String,
    pub country: String,
    pub currency: String,
    pub time_zone: String,
}
#[derive(Clone)]
pub struct Auth {
    pub request_id: Option<uuid::Uuid>,
    pub user: User,
    pub tenant: Tenant,
    pub csrf: String,
    pub session_hash: String,
    pub expires_at: DateTime<Utc>,
}
impl Auth {
    pub fn response(&self) -> Value {
        json!({"user":self.user,"tenant":self.tenant,"csrfToken":self.csrf})
    }
    pub fn require(&self, roles: &[&str]) -> ApiResult<()> {
        if roles.contains(&self.user.role.as_str()) {
            Ok(())
        } else {
            Err(ApiError::forbidden())
        }
    }
}
#[derive(sqlx::FromRow)]
struct SessionRow {
    user_id: Uuid,
    desk_branch: Option<Uuid>,
    mfa: bool,
    federated: bool,
    user_name: String,
    email: String,
    role: String,
    tenant_id: Uuid,
    tenant_name: String,
    code: String,
    country: String,
    currency: String,
    time_zone: String,
    csrf_token: String,
    expires_at: DateTime<Utc>,
}
pub async fn from_headers(state: &AppState, headers: &HeaderMap) -> ApiResult<Auth> {
    let token = headers
        .get("cookie")
        .and_then(|x| x.to_str().ok())
        .and_then(|v| {
            v.split(';')
                .find_map(|p| p.trim().strip_prefix("vet_session="))
        })
        .ok_or_else(ApiError::unauthenticated)?;
    if token.len() != 64 {
        return Err(ApiError::unauthenticated());
    }
    let session_hash = hash(token);
    let row=sqlx::query_as::<_,SessionRow>("SELECT u.id user_id,u.desk_branch,u.mfa_nonce IS NOT NULL mfa,u.oidc_subject IS NOT NULL federated,u.name user_name,u.email,u.role,t.id tenant_id,t.name tenant_name,t.code,t.country,t.currency,t.time_zone,s.csrf_token,s.expires_at FROM sessions s JOIN app_users u ON u.id=s.user_id JOIN tenants t ON t.id=u.tenant_id WHERE s.token_hash=$1 AND s.expires_at>now() AND u.active=true")
  .bind(&session_hash).fetch_optional(&state.pool).await?.ok_or_else(ApiError::unauthenticated)?;
    Ok(Auth {
        request_id: None,
        user: User {
            id: row.user_id,
            name: row.user_name,
            email: row.email,
            role: row.role,
            desk_branch: row.desk_branch,
            mfa: row.mfa,
            federated: row.federated,
        },
        tenant: Tenant {
            id: row.tenant_id,
            name: row.tenant_name,
            code: row.code,
            country: row.country,
            currency: row.currency,
            time_zone: row.time_zone,
        },
        csrf: row.csrf_token,
        session_hash,
        expires_at: row.expires_at,
    })
}
impl FromRequestParts<AppState> for Auth {
    type Rejection = ApiError;
    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> ApiResult<Self> {
        let mut auth = from_headers(state, &parts.headers).await?;
        if auth.user.desk_branch.is_some()
            && !matches!(
                parts.uri.path(),
                "/api/auth/me"
                    | "/api/auth/logout"
                    | "/api/auth/factor"
                    | "/api/desk"
                    | "/api/clinic/query"
                    | "/api/clinic/command"
                    | "/api/expansion/clinical/query"
                    | "/api/expansion/clinical/command"
                    | "/api/expansion/checkout/query"
                    | "/api/expansion/checkout/command"
                    | "/api/expansion/finance/query"
                    | "/api/expansion/finance/command"
                    | "/api/expansion/office/query"
                    | "/api/expansion/office/command"
                    | "/api/expansion/ward/query"
                    | "/api/expansion/ward/command"
                    | "/api/expansion/supply/query"
                    | "/api/expansion/supply/command"
                    | "/api/expansion/settlements/query"
                    | "/api/expansion/settlements/command"
            )
        {
            return Err(ApiError::forbidden());
        }
        auth.request_id = parts.extensions.get::<uuid::Uuid>().copied();
        if !matches!(
            parts.method,
            axum::http::Method::GET | axum::http::Method::HEAD | axum::http::Method::OPTIONS
        ) {
            let supplied = parts
                .headers
                .get("x-csrf-token")
                .and_then(|x| x.to_str().ok())
                .unwrap_or("");
            if !bool::from(auth.csrf.as_bytes().ct_eq(supplied.as_bytes())) {
                return Err(ApiError::new(
                    StatusCode::FORBIDDEN,
                    "csrf",
                    "Session verification failed. Refresh and try again.",
                ));
            }
        }
        Ok(auth)
    }
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Login {
    tenant_code: String,
    email: String,
    password: String,
    #[serde(default)]
    otp: String,
}
fn login_input(input: Value) -> ApiResult<Login> {
    let keys = &["tenantCode", "email", "password"];
    let body: Login =
        crate::contract::decode(input, &["tenantCode", "email", "password", "otp"], keys)?;
    let tenant_code = body.tenant_code.trim().to_lowercase();
    let email = body.email.trim().to_lowercase();
    for (field, value, limit) in [
        ("tenantCode", tenant_code.as_str(), 80usize),
        ("email", email.as_str(), 254),
        ("password", body.password.as_str(), 512),
    ] {
        if value.is_empty() || value.len() > limit {
            return Err(ApiError::invalid(
                field,
                if value.is_empty() {
                    "REQUIRED"
                } else {
                    "TOO_LONG"
                },
                "Enter a clinic code, email and password.",
            ));
        }
    }
    Ok(Login {
        tenant_code,
        email,
        password: body.password,
        otp: body.otp,
    })
}

pub async fn login(State(state): State<AppState>, Json(input): Json<Value>) -> ApiResult<Response> {
    let Login {
        tenant_code,
        email,
        password,
        otp,
    } = login_input(input)?;
    let key = hash(&format!("{tenant_code}:{email}"));
    let mut tx = state.pool.begin().await?;
    sqlx::query("DELETE FROM login_attempts WHERE ctid IN (SELECT ctid FROM login_attempts WHERE attempted_at<now()-interval '15 minutes' LIMIT 500)").execute(&mut *tx).await?;
    sqlx::query("DELETE FROM sessions WHERE token_hash IN (SELECT token_hash FROM sessions WHERE expires_at<now() LIMIT 500)").execute(&mut *tx).await?;
    sqlx::query("SELECT pg_advisory_xact_lock(hashtext($1)::bigint)")
        .bind(&key)
        .execute(&mut *tx)
        .await?;
    let count:i64=sqlx::query_scalar("SELECT count(*) FROM login_attempts WHERE key_hash=$1 AND attempted_at>now()-interval '15 minutes'").bind(&key).fetch_one(&mut *tx).await?;
    if count >= 10 {
        return Err(ApiError::new(
            StatusCode::TOO_MANY_REQUESTS,
            "rate_limited",
            "Too many sign-in attempts. Try again after 15 minutes.",
        ));
    }
    sqlx::query("INSERT INTO login_attempts(key_hash) VALUES($1)")
        .bind(&key)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    let row:Option<(Uuid,Uuid,String)>=sqlx::query_as("SELECT u.id,u.tenant_id,u.password_hash FROM app_users u JOIN tenants t ON t.id=u.tenant_id WHERE t.code=$1 AND u.email=$2 AND u.oidc_subject IS NULL AND u.active=true")
  .bind(&tenant_code).bind(&email).fetch_optional(&state.pool).await?;
    let verification_hash = row
        .as_ref()
        .map(|r| r.2.clone())
        .unwrap_or_else(|| state.dummy_password_hash.to_string());
    let _permit = state
        .password_slots
        .acquire()
        .await
        .map_err(|_| ApiError::unauthenticated())?;
    let valid = tokio::task::spawn_blocking(move || {
        PasswordHash::new(&verification_hash)
            .ok()
            .is_some_and(|ph| {
                Argon2::default()
                    .verify_password(password.as_bytes(), &ph)
                    .is_ok()
            })
    })
    .await
    .unwrap_or(false);
    if !valid || row.is_none() {
        return Err(ApiError::new(
            StatusCode::UNAUTHORIZED,
            "invalid_credentials",
            "Clinic code, email or password is incorrect.",
        ));
    }
    let (user_id, tenant_id, verified_hash) = row.ok_or_else(ApiError::unauthenticated)?;
    let mut tx = db::tenant_tx(&state.pool, tenant_id).await?;
    let (nonce,step):(Option<Uuid>,Option<i64>)=sqlx::query_as("SELECT mfa_nonce,mfa_step FROM app_users WHERE id=$1 AND tenant_id=$2 AND password_hash=$3 AND active AND oidc_subject IS NULL FOR UPDATE")
    .bind(user_id).bind(tenant_id).bind(verified_hash).fetch_optional(&mut *tx).await?.ok_or_else(ApiError::unauthenticated)?;
    if let Some(n) = nonce {
        crate::access::consume_factor(&mut tx, user_id, n, &otp, step).await?;
    }
    sqlx::query("DELETE FROM login_attempts WHERE key_hash=$1")
        .bind(&key)
        .execute(&mut *tx)
        .await?;
    issue_session(&state, tx, user_id).await
}

pub(crate) async fn issue_session(
    state: &AppState,
    mut tx: sqlx::Transaction<'_, sqlx::Postgres>,
    user_id: Uuid,
) -> ApiResult<Response> {
    let token = random_token();
    let csrf = random_token();
    let token_hash = hash(&token);
    sqlx::query("INSERT INTO sessions(token_hash,user_id,csrf_token,expires_at) VALUES($1,$2,$3,now()+interval '8 hours')").bind(&token_hash).bind(user_id).bind(&csrf).execute(&mut *tx).await?;
    tx.commit().await?;
    let cookie = format!(
        "vet_session={token}; Path=/api; HttpOnly; SameSite=Lax; Max-Age=28800{}",
        if state.secure_cookie { "; Secure" } else { "" }
    );
    let mut headers = HeaderMap::new();
    headers.insert(
        "set-cookie",
        HeaderValue::from_str(&cookie).map_err(|_| ApiError::unauthenticated())?,
    );
    let mut internal = HeaderMap::new();
    internal.insert(
        "cookie",
        HeaderValue::from_str(&format!("vet_session={token}")).unwrap(),
    );
    let auth = from_headers(state, &internal).await?;
    Ok((headers, Json(auth.response())).into_response())
}
pub async fn me(auth: Auth) -> Json<Value> {
    Json(auth.response())
}
pub async fn logout(State(state): State<AppState>, auth: Auth) -> ApiResult<Response> {
    sqlx::query("DELETE FROM sessions WHERE token_hash=$1")
        .bind(auth.session_hash)
        .execute(&state.pool)
        .await?;
    let cookie = format!(
        "vet_session=; Path=/api; HttpOnly; SameSite=Lax; Max-Age=0{}",
        if state.secure_cookie { "; Secure" } else { "" }
    );
    let mut headers = HeaderMap::new();
    headers.insert("set-cookie", HeaderValue::from_str(&cookie).unwrap());
    Ok((StatusCode::NO_CONTENT, headers).into_response())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn browser_mutations_require_matching_origin() {
        let mut headers = HeaderMap::new();
        headers.insert("host", HeaderValue::from_static("clinic.example:8443"));
        headers.insert(
            "origin",
            HeaderValue::from_static("https://clinic.example:8443"),
        );
        assert!(verify_origin(&headers).is_ok());
        headers.insert(
            "origin",
            HeaderValue::from_static("https://unrelated.example"),
        );
        assert!(verify_origin(&headers).is_err());
        headers.insert("origin", HeaderValue::from_static("null"));
        assert!(verify_origin(&headers).is_err());
    }

    #[test]
    fn cross_site_fetch_is_rejected_even_without_origin() {
        let mut headers = HeaderMap::new();
        assert!(verify_origin(&headers).is_ok());
        headers.insert("sec-fetch-site", HeaderValue::from_static("cross-site"));
        assert!(verify_origin(&headers).is_err());
    }
}

#[cfg(test)]
mod validation_tests {
    use super::*;
    #[test]
    fn credential_errors_are_field_specific_and_do_not_echo_values() {
        let invalid = json!({"tenantCode":"demo","email":null,"password":"fictional-value"});
        let error = login_input(invalid).err().expect("invalid email");
        assert_eq!(error.field.as_deref(), Some("email"));
        assert!(!error.message.contains("fictional-value"));
        let valid = login_input(
            json!({"tenantCode":" DEMO ","email":" X@Y.TEST ","password":" case sensitive "}),
        )
        .unwrap();
        assert_eq!(valid.tenant_code, "demo");
        assert_eq!(valid.email, "x@y.test");
        assert_eq!(valid.password, " case sensitive ");
    }
}
