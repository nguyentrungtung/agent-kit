// agent-kit: the composition root of an axum service — shape to copy into apps/api/src.
// Everything injectable sits behind a port trait, so handlers never touch sqlx or reqwest.
use std::sync::Arc;

use axum::{
    Router,
    extract::FromRef,
    http::StatusCode,
    response::{IntoResponse, Response},
    routing::get,
};
use tower_http::{
    limit::RequestBodyLimitLayer, timeout::TimeoutLayer, trace::TraceLayer,
};

/// Loaded once at startup; a missing variable must fail the process, not the first request.
#[derive(Debug, Clone)]
pub struct Config {
    pub database_url: String,
    pub bind_addr: std::net::SocketAddr,
}

#[derive(Clone)]
pub struct AppState {
    pub orders: Arc<dyn crate::ports::OrderRepository>,
    pub config: Arc<Config>,
}

// Hand a module only the part of the state it needs: `State(orders): State<OrdersState>`.
#[derive(Clone)]
pub struct OrdersState(pub Arc<dyn crate::ports::OrderRepository>);
impl FromRef<AppState> for OrdersState {
    fn from_ref(state: &AppState) -> Self {
        Self(Arc::clone(&state.orders))
    }
}

/// One error type for the whole API surface: domain errors in, status + stable JSON envelope out.
#[derive(Debug, thiserror::Error)]
pub enum ApiError {
    #[error("not found")]
    NotFound,
    #[error("invalid request: {0}")]
    Invalid(String),
    /// Anything unexpected: logged with its cause, never shown to the client.
    #[error(transparent)]
    Internal(#[from] anyhow::Error),
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let (status, code) = match &self {
            Self::NotFound => (StatusCode::NOT_FOUND, "not_found"),
            Self::Invalid(_) => (StatusCode::UNPROCESSABLE_ENTITY, "invalid_request"),
            Self::Internal(err) => {
                tracing::error!(error = ?err, "unhandled error");
                (StatusCode::INTERNAL_SERVER_ERROR, "internal")
            }
        };
        let body = axum::Json(serde_json::json!({
            "code": code,
            "message": if status == StatusCode::INTERNAL_SERVER_ERROR {
                "internal error".to_owned()
            } else {
                self.to_string()
            },
        }));
        (status, body).into_response()
    }
}

/// Middleware order IS the behaviour — outermost first. Keep this the only place it is decided.
pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/health", get(|| async { "ok" }))
        .merge(crate::routes::orders::routes())
        .layer(TimeoutLayer::new(std::time::Duration::from_secs(10)))
        .layer(RequestBodyLimitLayer::new(1024 * 1024))
        .layer(TraceLayer::new_for_http())
        .with_state(state)
}
