# engineering-thesis-escrow
Decentralized escrow system for peer-to-peer commerce, built on Ethereum smart contracts with a native iOS app.

The seller creates an offer (price and description) and shares an invite link; the buyer opens it and pays, which locks the funds in the contract until the item arrives, a timeout passes or the arbiter settles a dispute.

The contract is deployed and verified on Sepolia at
[`0xdD72B3a21a7532862AB5beC4501AD683Dc0849D8`](https://sepolia.etherscan.io/address/0xdD72B3a21a7532862AB5beC4501AD683Dc0849D8#code).

## Running locally

### Before a demo

```bash
./start-dev.sh
```

Starts Docker Desktop if needed, SurrealDB with the schema from `fixtures/setup.surql`, and the Rust backend on port 3000 (Ctrl+C stops it). Then open `escrow/escrow.xcodeproj` in Xcode and run the app on a simulator.

### One-time setup

Requirements: Xcode, Rust, Foundry, Docker Desktop, and [alloy-swift](https://github.com/anhelinakruk/alloy-swift) cloned to `../visoft/alloy-swift` next to this repository (the Xcode project references it as a local Swift package).

1. `cp .env.example .env` and set `RPC_URL` (Sepolia endpoint), `ESCROW_CONTRACT` and `JWT_SECRET`.
2. `cp escrow/Secrets.example.swift escrow/escrow/Secrets.swift` and put the same Sepolia endpoint in it.

Both files are git-ignored because they hold the RPC key.

### Network

`AppConfig.network` in `escrow/escrow/Config.swift` selects the chain: `.sepolia` (default) or `.anvil` for a local chain with the contract deployed by `contracts/script/Deploy.s.sol`.

## Contract

```bash
cd contracts
forge test              # unit, security and fuzz tests
forge coverage
```

The arbiter settles a dispute by calling the contract directly; `cast send`
asks the node for the gas estimate, which matters on Sepolia:

```bash
cast send <contract> "resolveForBuyer(uint256)" <id> --rpc-url <rpc> --account <arbiter>
# or "resolveForSeller(uint256)" to pay the seller, or split the amount:
cast send <contract> "resolveSplit(uint256,uint256)" <id> <wei to seller> --rpc-url <rpc> --account <arbiter>
```

`contracts/script/Resolve.s.sol` does the same on a local Anvil chain. On
Sepolia, forge's own gas estimate is too low (it simulates older gas pricing),
so the script needs `--gas-estimate-multiplier 400`.
