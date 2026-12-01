#!/usr/bin/env bash
# Starts everything the app needs on this Mac: Docker, SurrealDB with
# the schema, and the Rust backend (in the foreground; Ctrl+C stops it).
# The chain itself is Sepolia (or Anvil), configured in .env and Config.swift.
set -euo pipefail
cd "$(dirname "$0")"

set -a; source .env; set +a

export PATH="$PATH:/Applications/Docker.app/Contents/Resources/bin"
if ! docker info >/dev/null 2>&1; then
  open -a Docker
  echo "Waiting for Docker..."
  until docker info >/dev/null 2>&1; do sleep 2; done
fi
docker compose up -d

echo "Waiting for SurrealDB..."
until curl -sf "http://${SURREALDB_ADDRESS}/health" >/dev/null; do sleep 1; done

# Re-importing is harmless: definitions that already exist are reported as
# errors by SurrealDB and skipped, everything else is created.
curl -s -X POST -u "${SURREAL_USER}:${SURREAL_PASS}" \
  -H "surreal-ns: ${SURREALDB_NAMESPACE}" -H "surreal-db: ${SURREALDB_DATABASE}" \
  --data-binary @fixtures/setup.surql "http://${SURREALDB_ADDRESS}/import" >/dev/null

echo "Starting backend on :3000..."
cd server && exec cargo run
