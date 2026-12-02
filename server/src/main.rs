mod auth;
mod chain;
mod db;

use auth::Claims;
use axum::{
    extract::{Json, Path, Query, State},
    http::StatusCode,
    response::IntoResponse,
    routing::{get, post},
    Router,
};
use alloy::primitives::{keccak256, Address, B256};
use db::AppState;
use serde::{Deserialize, Serialize};
use std::net::SocketAddr;
use tower_http::cors::CorsLayer;

#[tokio::main]
async fn main() {
    dotenvy::dotenv().ok();
    auth::jwt_secret().expect("JWT_SECRET must be set");

    let db_address =
        std::env::var("SURREALDB_ADDRESS").unwrap_or_else(|_| "localhost:8000".to_string());
    let namespace =
        std::env::var("SURREALDB_NAMESPACE").unwrap_or_else(|_| "escrow".to_string());
    let database =
        std::env::var("SURREALDB_DATABASE").unwrap_or_else(|_| "wallet".to_string());
    let user = std::env::var("SURREAL_USER").unwrap_or_else(|_| "root".to_string());
    let pass = std::env::var("SURREAL_PASS").unwrap_or_else(|_| "root".to_string());
    let rpc_url =
        std::env::var("RPC_URL").unwrap_or_else(|_| "http://127.0.0.1:8545".to_string());
    let escrow_contract = std::env::var("ESCROW_CONTRACT")
        .unwrap_or_else(|_| "0x5FbDB2315678afecb367f032d93F642f64180aa3".to_string())
        .parse()
        .expect("ESCROW_CONTRACT is not a valid address");

    let mut app_state = AppState::new(
        &db_address,
        &user,
        &pass,
        &namespace,
        &database,
        rpc_url,
        escrow_contract,
    )
    .await
    .expect("Failed to connect to database");
    app_state.siwe_domain =
        std::env::var("SIWE_DOMAIN").unwrap_or_else(|_| "127.0.0.1:3000".to_string());
    app_state.chain_id = chain::chain_id(&app_state.rpc_url)
        .await
        .expect("Failed to read the chain id from RPC_URL");

    let app = Router::new()
        .route("/health", get(health))
        .route("/api/auth/nonce", get(auth::get_nonce))
        .route("/api/auth/verify", post(auth::verify_and_login))
        .route("/api/auth/me", get(auth::me))
        .route("/api/escrows/descriptions", get(get_descriptions))
        .route(
            "/api/escrows/:id/description",
            post(save_description).get(get_invite_description),
        )
        .layer(CorsLayer::permissive())
        .with_state(app_state);

    let addr = SocketAddr::from(([0, 0, 0, 0], 3000));
    let listener = tokio::net::TcpListener::bind(addr).await.unwrap();
    eprintln!("Server listening on {}", addr);
    axum::serve(listener, app).await.unwrap();
}

async fn health() -> &'static str {
    "ok"
}

const MAX_DESCRIPTION_CHARS: usize = 500;

#[derive(Debug, Deserialize)]
struct SaveDescriptionRequest {
    description: String,
}

fn validate_description(raw: &str) -> Result<&str, &'static str> {
    let description = raw.trim();
    if description.is_empty() {
        return Err("description is empty");
    }
    if description.chars().count() > MAX_DESCRIPTION_CHARS {
        return Err("description is longer than 500 characters");
    }
    Ok(description)
}

async fn save_description(
    claims: Claims,
    State(state): State<AppState>,
    Path(escrow_id): Path<u64>,
    Json(payload): Json<SaveDescriptionRequest>,
) -> axum::response::Response {
    let description = match validate_description(&payload.description) {
        Ok(d) => d,
        Err(why) => return error(StatusCode::BAD_REQUEST, why),
    };

    let caller = match state.get_user_address(&claims.sub).await {
        Ok(Some(address)) => address,
        Ok(None) => return error(StatusCode::UNAUTHORIZED, "unknown user"),
        Err(e) => return internal_error(e),
    };
    let onchain = match chain::escrow_record(&state.rpc_url, state.escrow_contract, escrow_id).await {
        Ok(record) => record,
        Err(e) => return internal_error(e),
    };
    if let Err((status, why)) = check_can_describe(&caller, onchain.seller) {
        return error(status, why);
    }
    if let Err((status, why)) = check_matches_terms(description, onchain.terms_hash) {
        return error(status, why);
    }

    match state.has_description(escrow_id).await {
        Ok(true) => return error(StatusCode::CONFLICT, "description already set"),
        Ok(false) => {}
        Err(e) => return internal_error(e),
    }
    let invite_key = siwe::generate_nonce();
    match state.save_description(escrow_id, description, &invite_key).await {
        Ok(()) => StatusCode::CREATED.into_response(),
        Err(e) => internal_error(e),
    }
}

fn is(address: Address, caller: &str) -> bool {
    address.to_string().eq_ignore_ascii_case(caller)
}

fn check_can_describe(caller: &str, seller: Address) -> Result<(), (StatusCode, &'static str)> {
    if seller.is_zero() {
        return Err((StatusCode::NOT_FOUND, "escrow does not exist"));
    }
    if !is(seller, caller) {
        return Err((StatusCode::FORBIDDEN, "only the seller can describe the offer"));
    }
    Ok(())
}

fn check_matches_terms(description: &str, terms_hash: B256) -> Result<(), (StatusCode, &'static str)> {
    if keccak256(description.as_bytes()) != terms_hash {
        return Err((StatusCode::BAD_REQUEST, "description does not match the terms hash in the contract"));
    }
    Ok(())
}

#[derive(Debug, PartialEq)]
enum Reader {
    Seller,
    Buyer,
}

fn description_reader(caller: &str, buyer: Address, seller: Address) -> Option<Reader> {
    if is(seller, caller) {
        Some(Reader::Seller)
    } else if !buyer.is_zero() && is(buyer, caller) {
        Some(Reader::Buyer)
    } else {
        None
    }
}

#[derive(Debug, Deserialize)]
struct DescriptionsQuery {
    ids: String,
}

#[derive(Debug, Serialize)]
struct DescriptionResponse {
    escrow_id: i64,
    description: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    invite_key: Option<String>,
}

async fn get_descriptions(
    claims: Claims,
    State(state): State<AppState>,
    Query(query): Query<DescriptionsQuery>,
) -> axum::response::Response {
    let caller = match state.get_user_address(&claims.sub).await {
        Ok(Some(address)) => address.to_lowercase(),
        Ok(None) => return error(StatusCode::UNAUTHORIZED, "unknown user"),
        Err(e) => return internal_error(e),
    };
    let ids: Result<Vec<u64>, _> = query
        .ids
        .split(',')
        .filter(|s| !s.is_empty())
        .map(str::parse)
        .collect();
    let Ok(ids) = ids else {
        return error(StatusCode::BAD_REQUEST, "ids must be comma-separated numbers");
    };
    let rows = match state.get_descriptions(&ids).await {
        Ok(rows) => rows,
        Err(e) => return internal_error(e),
    };

    let mut visible = Vec::new();
    // Only escrows where the caller is the buyer or the seller.
    for row in rows {
        let onchain =
            match chain::escrow_record(&state.rpc_url, state.escrow_contract, row.escrow_id as u64).await {
                Ok(record) => record,
                Err(e) => return internal_error(e),
            };
        if let Some(reader) = description_reader(&caller, onchain.buyer, onchain.seller) {
            visible.push(DescriptionResponse {
                escrow_id: row.escrow_id,
                description: row.description,
                invite_key: (reader == Reader::Seller).then_some(row.invite_key),
            });
        }
    }
    (StatusCode::OK, Json(visible)).into_response()
}

#[derive(Debug, Deserialize)]
struct InviteQuery {
    key: String,
}

// Wrong key and missing description both return 404.
async fn get_invite_description(
    _claims: Claims,
    State(state): State<AppState>,
    Path(escrow_id): Path<u64>,
    Query(query): Query<InviteQuery>,
) -> axum::response::Response {
    match state.get_descriptions(&[escrow_id]).await {
        Ok(rows) => match rows.into_iter().find(|row| row.invite_key == query.key) {
            Some(row) => (
                StatusCode::OK,
                Json(DescriptionResponse {
                    escrow_id: row.escrow_id,
                    description: row.description,
                    invite_key: None,
                }),
            )
                .into_response(),
            None => error(StatusCode::NOT_FOUND, "no description for this invite"),
        },
        Err(e) => internal_error(e),
    }
}

fn error(status: StatusCode, message: &str) -> axum::response::Response {
    (status, Json(serde_json::json!({ "error": message }))).into_response()
}

fn internal_error(e: anyhow::Error) -> axum::response::Response {
    eprintln!("db error: {}", e);
    (
        StatusCode::INTERNAL_SERVER_ERROR,
        Json(serde_json::json!({ "error": e.to_string() })),
    )
        .into_response()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validate_description_trims_and_limits() {
        assert_eq!(validate_description("  MacBook Pro 14  "), Ok("MacBook Pro 14"));
        assert!(validate_description("   ").is_err());
        assert!(validate_description(&"a".repeat(500)).is_ok());
        assert!(validate_description(&"a".repeat(501)).is_err());
        assert!(validate_description(&"ż".repeat(500)).is_ok());
    }

    const BUYER: Address = Address::repeat_byte(0xb0);
    const SELLER: Address = Address::repeat_byte(0x5e);
    const STRANGER: &str = "0x9965507d1a55bcc2695c58ba16fb37d819b0a4dc";

    fn lower(a: Address) -> String {
        a.to_string().to_lowercase()
    }

    #[test]
    fn only_the_seller_can_describe() {
        assert_eq!(check_can_describe(&lower(SELLER), SELLER), Ok(()));
        assert_eq!(check_can_describe(&SELLER.to_string(), SELLER), Ok(()));
        assert_eq!(
            check_can_describe(&lower(BUYER), SELLER).unwrap_err().0,
            StatusCode::FORBIDDEN
        );
        assert_eq!(check_can_describe(STRANGER, SELLER).unwrap_err().0, StatusCode::FORBIDDEN);
        assert_eq!(
            check_can_describe(&lower(SELLER), Address::ZERO).unwrap_err().0,
            StatusCode::NOT_FOUND
        );
    }

    #[test]
    fn description_must_match_the_committed_hash() {
        let terms = "MacBook Pro 14, used";
        assert_eq!(check_matches_terms(terms, keccak256(terms.as_bytes())), Ok(()));
        assert_eq!(
            check_matches_terms("MacBook Pro 14, new", keccak256(terms.as_bytes())).unwrap_err().0,
            StatusCode::BAD_REQUEST
        );
        assert!(check_matches_terms(terms, B256::ZERO).is_err());
    }

    #[test]
    fn only_parties_read_descriptions_and_only_the_seller_gets_the_key() {
        assert_eq!(description_reader(&lower(SELLER), BUYER, SELLER), Some(Reader::Seller));
        assert_eq!(description_reader(&lower(BUYER), BUYER, SELLER), Some(Reader::Buyer));
        assert_eq!(description_reader(STRANGER, BUYER, SELLER), None);
        assert_eq!(description_reader(&lower(BUYER), Address::ZERO, SELLER), None);
        assert_eq!(description_reader(&lower(Address::ZERO), Address::ZERO, SELLER), None);
    }
}
