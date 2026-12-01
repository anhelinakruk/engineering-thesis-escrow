use alloy::signers::Signature;
use axum::{
    async_trait,
    extract::{FromRequestParts, State},
    http::{request::Parts, HeaderMap, HeaderValue, StatusCode},
    response::{IntoResponse, Response},
    Json, RequestPartsExt,
};
use axum_extra::{
    headers::{authorization::Bearer, Authorization, Cookie},
    TypedHeader,
};
use jsonwebtoken::{decode, encode, DecodingKey, EncodingKey, Header, Validation};
use serde::{Deserialize, Serialize};
use siwe::generate_nonce;
use std::str::FromStr;

use crate::db::AppState;

#[derive(Debug, Serialize)]
pub struct ApiError {
    pub code: u16,
    pub message: String,
    pub details: String,
}

#[derive(Debug)]
pub struct AppError(pub anyhow::Error);

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        eprintln!("Application error: {:?}", self.0);
        let body = ApiError {
            code: 500,
            message: "Internal server error".to_string(),
            details: self.0.to_string(),
        };
        (StatusCode::INTERNAL_SERVER_ERROR, Json(body)).into_response()
    }
}

impl<E> From<E> for AppError
where
    E: Into<anyhow::Error>,
{
    fn from(err: E) -> Self {
        Self(err.into())
    }
}

#[derive(Debug)]
pub enum AuthError {
    MissingCredentials,
    InvalidToken,
    TokenExpired,
}

impl IntoResponse for AuthError {
    fn into_response(self) -> Response {
        let (status, details) = match self {
            AuthError::MissingCredentials => {
                (StatusCode::UNAUTHORIZED, "Missing or invalid authorization credentials")
            }
            AuthError::InvalidToken => (StatusCode::UNAUTHORIZED, "Invalid token"),
            AuthError::TokenExpired => (StatusCode::UNAUTHORIZED, "Token has expired"),
        };
        let body = ApiError {
            code: status.as_u16(),
            message: "Unauthorized".to_string(),
            details: details.to_string(),
        };
        (status, Json(body)).into_response()
    }
}

#[derive(Debug, Serialize, Deserialize)]
pub struct GenerateNonceResponse {
    pub nonce: String,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct VerifySignatureRequest {
    pub message: String,
    pub signature: String,
    pub address: String,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct AuthResponse {
    pub access_token: String,
    pub user_id: String,
}

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct Claims {
    pub exp: usize,
    pub sub: String,
}

pub fn jwt_secret() -> anyhow::Result<String> {
    secret_from(std::env::var("JWT_SECRET").ok())
}

fn secret_from(value: Option<String>) -> anyhow::Result<String> {
    match value {
        Some(secret) if !secret.trim().is_empty() => Ok(secret),
        _ => Err(anyhow::anyhow!("JWT_SECRET is not set")),
    }
}

pub fn generate_jwt(user_id: String) -> Result<String, AppError> {
    let exp = chrono::Utc::now()
        .checked_add_signed(chrono::Duration::days(7))
        .unwrap()
        .timestamp() as usize;
    let claims = Claims { exp, sub: user_id };
    let secret = jwt_secret()?;
    let token = encode(
        &Header::default(),
        &claims,
        &EncodingKey::from_secret(secret.as_ref()),
    )?;
    Ok(token)
}

pub fn verify_jwt(token: String) -> Result<Claims, AppError> {
    let secret = jwt_secret()?;
    let token_data = decode::<Claims>(
        &token,
        &DecodingKey::from_secret(secret.as_ref()),
        &Validation::default(),
    )?;
    Ok(token_data.claims)
}

#[async_trait]
impl FromRequestParts<AppState> for Claims {
    type Rejection = AuthError;

    async fn from_request_parts(
        parts: &mut Parts,
        _state: &AppState,
    ) -> Result<Self, Self::Rejection> {
        if let Ok(cookies) = parts.extract::<TypedHeader<Cookie>>().await {
            if let Some(token) = cookies.get("token") {
                return verify_jwt(token.to_string()).map_err(|_| AuthError::InvalidToken);
            }
        }
        if let Ok(TypedHeader(Authorization(bearer))) =
            parts.extract::<TypedHeader<Authorization<Bearer>>>().await
        {
            return verify_jwt(bearer.token().to_string()).map_err(|_| AuthError::InvalidToken);
        }
        Err(AuthError::MissingCredentials)
    }
}

pub async fn get_nonce(
    State(state): State<AppState>,
) -> Result<Json<GenerateNonceResponse>, AppError> {
    let nonce = generate_nonce();
    state.save_nonce(&nonce).await?;
    Ok(Json(GenerateNonceResponse { nonce }))
}

pub async fn verify_and_login(
    State(state): State<AppState>,
    Json(payload): Json<VerifySignatureRequest>,
) -> Result<(HeaderMap, Json<AuthResponse>), AppError> {
    let message: siwe::Message = payload
        .message
        .parse()
        .map_err(|e| anyhow::anyhow!("Not a SIWE message: {e}"))?;
    check_message(&message, &state.siwe_domain, state.chain_id).map_err(|why| anyhow::anyhow!(why))?;

    let signature = Signature::from_str(&payload.signature)
        .map_err(|_| anyhow::anyhow!("Invalid signature format"))?;
    let signature: [u8; 65] = signature.as_bytes();
    message
        .verify_eip191(&signature)
        .map_err(|_| anyhow::anyhow!("Signature verification failed"))?;
    if !siwe::eip55(&message.address).eq_ignore_ascii_case(&payload.address) {
        return Err(anyhow::anyhow!("Signature verification failed").into());
    }
    let nonce = message.nonce.clone();

    // Nonce is consumed only after the signature is verified.
    state
        .take_nonce(&nonce)
        .await?
        .ok_or_else(|| anyhow::anyhow!("Invalid or expired nonce"))?;

    let user = match state.get_user_by_address(&payload.address).await? {
        Some(u) => u,
        None => state.create_user(&payload.address).await?,
    };

    let user_id = user
        .id
        .ok_or_else(|| anyhow::anyhow!("User ID not found"))?
        .to_string();

    let token = generate_jwt(user_id.clone())?;

    let mut headers = HeaderMap::new();
    headers.insert(
        axum::http::header::SET_COOKIE,
        HeaderValue::from_str(&format!("token={}; HttpOnly; Path=/; Max-Age=604800", token))?,
    );

    Ok((headers, Json(AuthResponse { access_token: token, user_id })))
}

pub async fn me(claims: Claims, State(state): State<AppState>) -> Response {
    match state.get_user_address(&claims.sub).await {
        Ok(Some(address)) => Json(serde_json::json!({ "address": address })).into_response(),
        Ok(None) => {
            let body = ApiError {
                code: 401,
                message: "Unauthorized".to_string(),
                details: "unknown user".to_string(),
            };
            (StatusCode::UNAUTHORIZED, Json(body)).into_response()
        }
        Err(e) => AppError(e).into_response(),
    }
}

// ERC-4361: the message must be for this server, this chain and not expired.
fn check_message(message: &siwe::Message, domain: &str, chain_id: u64) -> Result<(), &'static str> {
    if message.domain.as_str() != domain {
        return Err("SIWE message is for another domain");
    }
    if message.chain_id != chain_id {
        return Err("SIWE message is for another chain");
    }
    if !message.valid_now() {
        return Err("SIWE message has expired");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const SIWE: &str = "127.0.0.1:3000 wants you to sign in with your Ethereum account:
0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266

Sign in to Escrow

URI: http://127.0.0.1:3000
Version: 1
Chain ID: 11155111
Nonce: qMJaOZ9PBqPgVj5j4
Issued At: 2026-12-01T10:00:00Z
Expiration Time: 2999-01-01T00:00:00Z";

    #[test]
    fn siwe_message_must_match_domain_chain_and_time() {
        let message: siwe::Message = SIWE.parse().unwrap();
        assert!(check_message(&message, "127.0.0.1:3000", 11155111).is_ok());
        assert!(check_message(&message, "evil.example", 11155111).is_err());
        assert!(check_message(&message, "127.0.0.1:3000", 1).is_err());
        let expired: siwe::Message = SIWE.replace("2999-01-01", "2020-01-01").parse().unwrap();
        assert!(check_message(&expired, "127.0.0.1:3000", 11155111).is_err());
        // Any signed text with a "Nonce:" line used to be enough.
        assert!("Hello\nNonce: qMJaOZ9PBqPgVj5j4".parse::<siwe::Message>().is_err());
    }

    #[test]
    fn jwt_secret_is_required() {
        assert!(secret_from(None).is_err());
        assert!(secret_from(Some("  ".to_string())).is_err());
        assert_eq!(secret_from(Some("s3cret".to_string())).unwrap(), "s3cret");
    }
}
