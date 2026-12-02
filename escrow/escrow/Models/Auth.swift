//
//  Auth.swift
//  escrow
//

import Foundation

struct NonceResponse: Decodable {
    let nonce: String
}

struct AuthResponse: Decodable {
    let accessToken: String
    let userId: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case userId = "user_id"
    }
}

struct SIWEMessage {
    let domain: String
    let address: String
    let statement: String
    let uri: String
    let version: String
    let chainId: Int
    let nonce: String
    var issuedAt = Date()

    private static let iso = ISO8601DateFormatter()

    func format() -> String {
        """
        \(domain) wants you to sign in with your Ethereum account:
        \(address)

        \(statement)

        URI: \(uri)
        Version: \(version)
        Chain ID: \(chainId)
        Nonce: \(nonce)
        Issued At: \(Self.iso.string(from: issuedAt))
        Expiration Time: \(Self.iso.string(from: issuedAt.addingTimeInterval(5 * 60)))
        """
    }
}

enum JWT {
    static func expiry(of token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = parts[1]
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = claims["exp"] as? Double
        else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    // Only reads exp, the server checks the signature.
    static func needsRenewal(_ token: String, now: Date = .now, margin: TimeInterval = 60) -> Bool {
        guard let expiry = expiry(of: token) else { return true }
        return expiry.timeIntervalSince(now) < margin
    }
}
