//
//  Escrow.swift
//  escrow
//

import Foundation

typealias EthAddress = String

// Same order as Escrow.State in the contract.
enum EscrowState: String {
    case created
    case funded
    case shipped
    case completed
    case disputed
    case refunded
    case resolved
    case cancelled
}

enum EscrowAction {
    case cancel
    case markShipped
    case confirmReceipt
    case refundExpired
    case autoComplete
    case raiseDispute
}

struct Escrow: Identifiable, Hashable {
    let id: UInt64
    let buyer: EthAddress?
    let seller: EthAddress
    let amountWei: String
    let state: EscrowState
    let shipDeadline: Date?
    let confirmDeadline: Date?
    var description: String? = nil
    var inviteKey: String? = nil
    var inviteSigner: EthAddress = ""
    var termsHash = ""
    var joinKey: String? = nil
}

// Decimal, not Double: 18 decimal places don't fit in a Double.
enum Wei {
    private static let perEth = Decimal(sign: .plus, exponent: 18, significand: 1)

    static func from(eth: String) -> String? {
        let normalized = eth.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        // Decimal(string:) also accepts a valid prefix ("0.5.1" -> 0.5).
        guard normalized.wholeMatch(of: /\d+(\.\d*)?|\.\d+/) != nil,
              let value = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")),
              value > 0
        else { return nil }

        var wei = value * perEth
        var rounded = Decimal()
        NSDecimalRound(&rounded, &wei, 0, .plain)
        guard rounded == wei else { return nil }
        return rounded.description
    }

    static func toEth(_ wei: String) -> Decimal {
        (Decimal(string: wei) ?? 0) / perEth
    }
}

// The server counts Unicode scalars (Rust chars()), an emoji can be several.
enum Terms {
    static let maxScalars = 500

    static func limited(_ text: String) -> String {
        guard text.unicodeScalars.count > maxScalars else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.prefix(maxScalars)))
    }
}
