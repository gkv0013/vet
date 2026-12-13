//! Explicit page requests get metadata. Omitted paging preserves existing array contracts.
use crate::{
    db,
    error::{ApiError, ApiResult},
};
use axum::Json;
use serde::Deserialize;
use serde_json::{json, Value};
use sqlx::{PgPool, Postgres, Transaction};
use uuid::Uuid;

#[derive(Deserialize, Default)]
#[serde(deny_unknown_fields)]
pub struct Filter {
    page: Option<u32>,
    size: Option<u32>,
    #[serde(default)]
    q: String,
    #[serde(default)]
    status: String,
}

pub struct Page {
    pub offset: i64,
    pub limit: i64,
    pub q: String,
    pub status: String,
    number: u32,
    legacy: bool,
}
impl Filter {
    pub fn validate(self, default: u32, search: bool, masters: bool) -> ApiResult<Page> {
        let number = self.page.unwrap_or(0);
        let legacy = self.page.is_none()
            && self.size.is_none()
            && self.q.is_empty()
            && self.status.is_empty();
        let size = self.size.unwrap_or(if legacy { default } else { 50 });
        if number > 1_000_000 {
            return Err(ApiError::invalid(
                "page",
                "INVALID_PAGE",
                "Choose a smaller page.",
            ));
        }
        if !legacy && !(1..=500).contains(&size) {
            return Err(ApiError::invalid(
                "size",
                "INVALID_PAGE_SIZE",
                "Choose 1 to 500 records.",
            ));
        }
        if (!search && !self.q.is_empty()) || self.q.chars().count() > 200 || self.q.contains('\0')
        {
            return Err(ApiError::invalid(
                "q",
                "INVALID_SEARCH",
                "Check the search field and use at most 200 characters.",
            ));
        }
        if !self.status.is_empty()
            && (!masters || !matches!(self.status.as_str(), "all" | "active" | "inactive"))
        {
            return Err(ApiError::invalid(
                "status",
                "INVALID_FILTER",
                "Check the status filter.",
            ));
        }
        Ok(Page {
            offset: i64::from(number) * i64::from(size),
            limit: i64::from(size),
            q: self.q.trim().to_owned(),
            status: self.status,
            number,
            legacy,
        })
    }
}
impl Page {
    pub fn result(&self, mut items: Vec<Value>, revision: i64) -> Json<Value> {
        let more = items.len() > self.limit as usize;
        items.truncate(self.limit as usize);
        if self.legacy {
            return Json(json!(items));
        }
        Json(
            json!({"items":items,"more":more,"page":self.number,"size":self.limit,"revision":revision.to_string()}),
        )
    }
}
// A revision and its page must see the same committed state.
pub async fn snapshot(
    pool: &PgPool,
    tenant: Uuid,
) -> ApiResult<(Transaction<'static, Postgres>, i64)> {
    let mut tx = pool.begin().await?;
    sqlx::query("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY")
        .execute(&mut *tx)
        .await?;
    db::set_tenant(&mut tx, tenant).await?;
    let revision =
        sqlx::query_scalar("SELECT coalesce(max(id),0) FROM audit_events WHERE tenant_id=$1")
            .bind(tenant)
            .fetch_one(&mut *tx)
            .await?;
    Ok((tx, revision))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn boundaries_and_shape() {
        let old = Filter::default().validate(1000, true, false).unwrap();
        assert!(old.result(vec![], 1).0.is_array());
        let page = Filter {
            page: Some(1),
            size: Some(2),
            ..Default::default()
        }
        .validate(500, true, false)
        .unwrap();
        assert_eq!(page.offset, 2);
        let out = page.result(vec![json!(1), json!(2), json!(3)], 9).0;
        assert_eq!(out["items"], json!([1, 2]));
        assert_eq!(out["more"], true);
        for size in [0, 501, u32::MAX] {
            assert!(Filter {
                size: Some(size),
                ..Default::default()
            }
            .validate(500, false, false)
            .is_err());
        }
    }
}
