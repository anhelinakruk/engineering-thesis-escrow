//
//  WalletService.swift
//  escrow
//

import Foundation
import Security
import AlloySwift

struct Mnemonic: Hashable {
    let words: [String]
    var phrase: String { words.joined(separator: " ") }
}

enum WalletError: Error, LocalizedError {
    case invalidPhrase
    case entropyFailure
    case keychain

    var errorDescription: String? {
        switch self {
        case .invalidPhrase:
            return "That recovery phrase isn't valid. Check the words and spacing."
        case .entropyFailure:
            return "Couldn't generate secure randomness for the wallet."
        case .keychain:
            return "Couldn't save the wallet on this device. Try again."
        }
    }
}

protocol WalletService {
    func createWallet() async throws -> Mnemonic
    func importWallet(phrase: String) async throws
}

struct AlloyWalletService: WalletService {
    private let keychain = KeychainStore(service: WalletKeychainKeys.service)

    func createWallet() async throws -> Mnemonic {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw WalletError.entropyFailure
        }

        let phrase = try await generateMnemonic(bytes: Data(bytes))
        let address = try await deriveAddressFromMnemonic(mnemonic: phrase)

        try store(phrase, address: address)

        return Mnemonic(words: phrase.split(separator: " ").map(String.init))
    }

    static func words(of phrase: String) -> [String] {
        phrase.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
    }

    func importWallet(phrase: String) async throws {
        let words = Self.words(of: phrase)
        let normalized = words.joined(separator: " ")
        guard words.count == 12 || words.count == 24 else {
            throw WalletError.invalidPhrase
        }

        let address: String
        do {
            // Rust checks the BIP-39 wordlist and checksum.
            address = try await deriveAddressFromMnemonic(mnemonic: normalized)
        } catch {
            throw WalletError.invalidPhrase
        }

        try store(normalized, address: address)
    }

    private func store(_ phrase: String, address: String) throws {
        guard keychain.save(phrase, for: WalletKeychainKeys.mnemonic),
              keychain.save(address, for: WalletKeychainKeys.address)
        else {
            keychain.delete(WalletKeychainKeys.mnemonic)
            throw WalletError.keychain
        }
    }
}
