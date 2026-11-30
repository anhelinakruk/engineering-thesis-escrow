//
//  EscrowService.swift
//  escrow
//
//  The boundary between the SwiftUI layer and the escrows. On-chain work
//  (ABI encoding, signing, RPC) happens in Rust via AlloySwift; the deal
//  descriptions come from the backend. This file passes the Keychain-held
//  mnemonic / JWT down and maps the results to app models.
//

import Foundation
import AlloySwift

enum EscrowError: Error, LocalizedError {
    case noWallet
    case invalidAmount
    case invalidAddress
    /// The chain or the contract said no; carries its reason when there is one.
    case chain(String)

    var errorDescription: String? {
        switch self {
        case .noWallet:
            return "No wallet on this device."
        case .invalidAmount:
            return "Enter an amount greater than zero."
        case .invalidAddress:
            return "That isn't a valid Ethereum address."
        case .chain(let why):
            return why
        }
    }
}

protocol EscrowService {
    var myAddress: EthAddress { get }

    // MARK: Reads
    func listEscrows() async throws -> [Escrow]
    /// `inviteKey` comes from an invite link and unlocks the description for
    /// someone who isn't a party yet.
    func escrow(id: UInt64, inviteKey: String?) async throws -> Escrow
    func balanceWei() async throws -> String
    func pendingWithdrawalWei() async throws -> String

    /// True when `joinKey` (from a link) is the escrow's invite key.
    func isInviteKey(_ joinKey: String, for escrow: Escrow) -> Bool

    // MARK: Writes
    /// Creates and funds a new escrow committed to `terms` (trimmed, may be
    /// empty); returns the id to share with the seller.
    func createEscrow(amountWei: String, terms: String) async throws -> UInt64
    /// Seller joins with the invite key from the link.
    func join(id: UInt64, joinKey: String) async throws
    /// Write-once deal terms; only the escrow's buyer may set them.
    func saveDescription(_ description: String, escrowId: UInt64) async throws
    func perform(_ action: EscrowAction, id: UInt64) async throws
    func withdraw() async throws
    /// Plain ETH transfer from the wallet to any address.
    func transfer(to: EthAddress, amountWei: String) async throws
}

struct AlloyEscrowService: EscrowService {
    private let keychain = KeychainStore(service: WalletKeychainKeys.service)
    private let backend = BackendService()
    private let rpcURL = AppConfig.rpcURL
    private let contract = AppConfig.escrowContract

    var myAddress: EthAddress {
        keychain.read(WalletKeychainKeys.address) ?? ""
    }

    func listEscrows() async throws -> [Escrow] {
        let infos = try await mapErrors {
            try await listEscrowsFor(rpcUrl: rpcURL, contract: contract, address: myAddress)
        }
        let escrows = await withDescriptions(infos.map(Escrow.init), committedTo: infos)
        return escrows.map { escrow in
            var escrow = escrow
            escrow.joinKey = keychain.read(joinKeyName(escrow.id))
            return escrow
        }
    }

    func escrow(id: UInt64, inviteKey: String?) async throws -> Escrow {
        let info = try await mapErrors {
            try await getEscrow(rpcUrl: rpcURL, contract: contract, id: id)
        }
        var escrow = await withDescriptions([Escrow(info)], committedTo: [info])[0]
        if escrow.description == nil, let inviteKey,
           let token = keychain.read(WalletKeychainKeys.token),
           let description = try? await backend.inviteDescription(escrowId: id, key: inviteKey, token: token),
           termsHash(description: description) == info.termsHash {
            escrow.description = description
        }
        escrow.joinKey = keychain.read(joinKeyName(id))
        return escrow
    }

    func isInviteKey(_ joinKey: String, for escrow: Escrow) -> Bool {
        (try? inviteKeyAddress(privateKey: joinKey)).map { sameAddress($0, escrow.inviteSigner) } ?? false
    }

    /// Keychain entry for the invite key of one of my escrows on this contract.
    private func joinKeyName(_ id: UInt64) -> String {
        "invite_key_\(contract.lowercased())_\(id)"
    }

    func saveDescription(_ description: String, escrowId: UInt64) async throws {
        guard let token = keychain.read(WalletKeychainKeys.token) else {
            throw EscrowError.noWallet
        }
        try await backend.saveDescription(escrowId: escrowId, description: description, token: token)
    }

    /// Descriptions are a nice-to-have: if the backend is unreachable the
    /// escrows still show, just without their terms. A description that
    /// doesn't hash to what the buyer committed to on-chain is dropped, so a
    /// tampered backend can't show different terms.
    private func withDescriptions(_ escrows: [Escrow], committedTo infos: [EscrowInfo]) async -> [Escrow] {
        guard let token = keychain.read(WalletKeychainKeys.token),
              let descriptions = try? await backend.descriptions(escrowIds: escrows.map(\.id), token: token)
        else { return escrows }
        let committed = Dictionary(uniqueKeysWithValues: infos.map { ($0.id, $0.termsHash) })
        return escrows.map { escrow in
            var escrow = escrow
            escrow.inviteKey = descriptions[escrow.id]?.inviteKey
            if let description = descriptions[escrow.id]?.description,
               termsHash(description: description) == committed[escrow.id] {
                escrow.description = description
            }
            return escrow
        }
    }

    func balanceWei() async throws -> String {
        try await mapErrors { try await getBalance(rpcUrl: rpcURL, address: myAddress) }
    }

    func pendingWithdrawalWei() async throws -> String {
        try await mapErrors {
            try await pendingWithdrawal(rpcUrl: rpcURL, contract: contract, address: myAddress)
        }
    }

    func createEscrow(amountWei: String, terms: String) async throws -> UInt64 {
        let mnemonic = try mnemonic()
        let invite = generateInviteKey()
        let id = try await mapErrors {
            try await AlloySwift.createEscrow(
                mnemonic: mnemonic, rpcUrl: rpcURL, contract: contract, amountWei: amountWei,
                inviteSigner: invite.address, termsHash: termsHash(description: terms)
            )
        }
        keychain.save(invite.privateKey, for: joinKeyName(id))
        return id
    }

    func join(id: UInt64, joinKey: String) async throws {
        let mnemonic = try mnemonic()
        _ = try await mapErrors {
            try await joinEscrow(mnemonic: mnemonic, rpcUrl: rpcURL, contract: contract, id: id, inviteKey: joinKey)
        }
    }

    func perform(_ action: EscrowAction, id: UInt64) async throws {
        let mnemonic = try mnemonic()
        _ = try await mapErrors {
            try await escrowAction(
                mnemonic: mnemonic, rpcUrl: rpcURL, contract: contract,
                action: action.alloy, id: id
            )
        }
    }

    func withdraw() async throws {
        let mnemonic = try mnemonic()
        _ = try await mapErrors {
            try await AlloySwift.withdraw(mnemonic: mnemonic, rpcUrl: rpcURL, contract: contract)
        }
    }

    func transfer(to: EthAddress, amountWei: String) async throws {
        guard isValidAddress(address: to) else { throw EscrowError.invalidAddress }
        let mnemonic = try mnemonic()
        _ = try await mapErrors {
            try await transferEth(mnemonic: mnemonic, rpcUrl: rpcURL, to: to, amountWei: amountWei)
        }
    }

    private func mnemonic() throws -> String {
        guard let mnemonic = keychain.read(WalletKeychainKeys.mnemonic) else {
            throw EscrowError.noWallet
        }
        return mnemonic
    }

    /// Rust errors arrive as one long provider string; keep only the
    /// contract's revert reason (e.g. "only buyer can confirm") when present,
    /// and turn an unreachable node into something a user can act on (NFR7).
    private func mapErrors<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as AlloyError {
            throw EscrowError.chain(Self.reason(error))
        }
    }

    static func reason(_ error: AlloyError) -> String {
        let message: String
        switch error {
        case .MnemonicError(let m), .AddressError(let m), .UrlError(let m), .ProviderError(let m):
            message = m
        }
        if message.contains("error sending request") {
            return "Can't reach the Ethereum network. Check your internet connection and try again."
        }
        if message.contains("OutOfFunds") || message.contains("insufficient funds") {
            return "Not enough ETH in your wallet to cover this amount plus the network fee."
        }
        guard let start = message.range(of: "execution reverted: ") else {
            return message
        }
        let reason = message[start.upperBound...]
        return String(reason.split(separator: ",", maxSplits: 1).first ?? reason)
    }
}

private extension Escrow {
    init(_ info: EscrowInfo) {
        self.init(
            id: info.id,
            buyer: info.buyer,
            seller: info.seller,
            amountWei: info.amountWei,
            state: EscrowState(info.state),
            shipDeadline: info.shipDeadline.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            confirmDeadline: info.confirmDeadline.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            inviteSigner: info.inviteSigner
        )
    }
}

private extension EscrowState {
    init(_ state: AlloySwift.EscrowState) {
        switch state {
        case .created: self = .created
        case .funded: self = .funded
        case .shipped: self = .shipped
        case .completed: self = .completed
        case .disputed: self = .disputed
        case .refunded: self = .refunded
        case .resolved: self = .resolved
        }
    }
}

private extension EscrowAction {
    var alloy: AlloySwift.EscrowAction {
        switch self {
        case .cancel: return .cancel
        case .markShipped: return .markShipped
        case .confirmReceipt: return .confirmReceipt
        case .refundExpired: return .refundExpired
        case .autoComplete: return .autoComplete
        case .raiseDispute: return .raiseDispute
        }
    }
}
