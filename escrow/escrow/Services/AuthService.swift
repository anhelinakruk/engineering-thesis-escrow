//
//  AuthService.swift
//  escrow
//

import Foundation
import AlloySwift

struct AuthService {
    private let backend: BackendService
    private let keychain = KeychainStore(service: WalletKeychainKeys.service)

    init(backend: BackendService = BackendService()) {
        self.backend = backend
    }

    enum AuthError: Error, LocalizedError {
        case noWallet

        var errorDescription: String? {
            switch self {
            case .noWallet:
                return "No wallet found on this device."
            }
        }
    }

    func prepareSIWEMessage() async throws -> String {
        guard let address = keychain.read(WalletKeychainKeys.address) else {
            throw AuthError.noWallet
        }
        let nonce = try await backend.getNonce()
        return SIWEMessage(
            domain: URL(string: AppConfig.backendBaseURL).map { "\($0.host ?? "localhost"):\($0.port ?? 80)" } ?? "localhost",
            address: address,
            statement: "Sign in to Escrow",
            uri: AppConfig.backendBaseURL,
            version: "1",
            chainId: AppConfig.chainId,
            nonce: nonce
        ).format()
    }

    @discardableResult
    func completeLogin(message: String) async throws -> AuthResponse {
        guard let mnemonic = keychain.read(WalletKeychainKeys.mnemonic),
              let address = keychain.read(WalletKeychainKeys.address) else {
            throw AuthError.noWallet
        }
        let signature = try await signMessage(mnemonic: mnemonic, message: message)
        let auth = try await backend.verifyAndLogin(
            message: message,
            signature: signature,
            address: address
        )
        guard keychain.save(auth.accessToken, for: WalletKeychainKeys.token) else {
            throw WalletError.keychain
        }
        return auth
    }

    func isSessionValid() async -> Bool {
        guard let token = keychain.read(WalletKeychainKeys.token) else { return false }
        // Offline is not a reason to ask for a new signature.
        return (try? await backend.isSessionValid(token: token)) ?? true
    }

    @discardableResult
    func login() async throws -> AuthResponse {
        let message = try await prepareSIWEMessage()
        return try await completeLogin(message: message)
    }
}
