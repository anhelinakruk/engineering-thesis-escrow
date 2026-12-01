//
//  EscrowDisplay.swift
//  escrow
//

import SwiftUI

extension String {
    var shortAddress: String {
        count > 12 ? "\(prefix(6))…\(suffix(4))" : self
    }
}

func sameAddress(_ a: EthAddress?, _ b: EthAddress?) -> Bool {
    guard let a, let b else { return false }
    return a.lowercased() == b.lowercased()
}

func ethText(_ wei: String) -> String {
    Wei.toEth(wei).formatted(.number.precision(.fractionLength(2...4)))
}

let networkFeeNote = "Small network fee (gas)"

struct AddressAvatar: View {
    let address: EthAddress?
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let address {
                Text(String(address.dropFirst(2).prefix(2)).uppercased())
            } else {
                Image(systemName: "hourglass")
            }
        }
        .font(size > 60 ? .title2.weight(.semibold) : .subheadline.weight(.semibold))
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(address.map(Self.color) ?? Color.white.opacity(0.08), in: Circle())
    }

    private static func color(for address: EthAddress) -> Color {
        let hue = address.lowercased().unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 360 }
        return Color(hue: Double(hue) / 360, saturation: 0.45, brightness: 0.75)
    }
}

extension EscrowState {
    var label: String {
        switch self {
        case .created: return "Created"
        case .funded: return "Funded"
        case .shipped: return "Sent"
        case .completed: return "Completed"
        case .refunded: return "Refunded"
        case .disputed: return "Disputed"
        case .resolved: return "Resolved"
        case .cancelled: return "Cancelled"
        }
    }

    var color: Color {
        switch self {
        case .completed: return Color(red: 0.36, green: 0.78, blue: 0.55)
        case .funded: return Color(red: 0.55, green: 0.45, blue: 0.90)
        case .created: return Color(red: 0.78, green: 0.62, blue: 0.45)
        case .shipped: return Color(red: 0.40, green: 0.60, blue: 0.90)
        case .refunded: return Color(red: 0.90, green: 0.40, blue: 0.45)
        case .disputed: return Color(red: 0.90, green: 0.62, blue: 0.30)
        case .resolved: return Color(red: 0.62, green: 0.55, blue: 0.85)
        case .cancelled: return Color(white: 0.55)
        }
    }
}

extension Escrow {
    func isBuyer(_ me: EthAddress) -> Bool { sameAddress(buyer, me) }

    // An offer created with a description commits to its hash; zero means no description.
    var hasTerms: Bool { !termsHash.isEmpty && termsHash.contains { $0 != "0" && $0 != "x" } }

    func counterparty(of me: EthAddress) -> EthAddress? {
        isBuyer(me) ? seller : buyer
    }

    var arbiterMailURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = AppConfig.arbiterEmail
        components.queryItems = [URLQueryItem(name: "subject", value: "Escrow #\(id) – dispute")]
        return components.url
    }

    var inviteURL: URL {
        var components = URLComponents()
        components.scheme = "escrow"
        components.host = "join"
        components.path = "/\(id)"
        components.queryItems = [("k", inviteKey), ("j", joinKey)]
            .compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        if components.queryItems?.isEmpty == true { components.queryItems = nil }
        return components.url!
    }
}

extension View {
    // Attached per screen: an alert under a sheet is never shown.
    func escrowErrorAlert(_ vm: EscrowViewModel) -> some View {
        alert(
            "Something went wrong",
            isPresented: Binding(
                get: { vm.errorMessage != nil },
                set: { if !$0 { vm.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }
}
