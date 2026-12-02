//
//  EscrowViewModel.swift
//  escrow
//

import Foundation
import Combine

@MainActor
final class EscrowViewModel: ObservableObject {
    @Published var escrows: [Escrow] = []
    @Published var balanceWei = "0"
    @Published var pendingWithdrawalWei = "0"
    @Published var isLoading = false
    @Published var isSending = false
    @Published var errorMessage: String?
    @Published var invite: Escrow?

    private let service: EscrowService

    init(service: EscrowService = AlloyEscrowService()) {
        self.service = service
    }

    var myAddress: EthAddress { service.myAddress }

    var active: [Escrow] {
        escrows.filter { [.created, .funded, .shipped, .disputed].contains($0.state) }
    }

    var history: [Escrow] {
        escrows.filter { [.completed, .refunded, .resolved, .cancelled].contains($0.state) }
    }

    func refresh(silent: Bool = false) async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let list = service.listEscrows()
            async let balance = service.balanceWei()
            async let pending = service.pendingWithdrawalWei()
            let fresh = try await (list, balance, pending)
            // A cancelled refresh may have lost the descriptions request, don't publish half a result.
            guard !Task.isCancelled else { return }
            (escrows, balanceWei, pendingWithdrawalWei) = fresh
        } catch {
            if !silent { errorMessage = error.localizedDescription }
        }
    }

    func keepRefreshing(every seconds: Double = 15) async {
        await refresh()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(seconds))
            await refresh(silent: true)
        }
    }

    func escrow(id: UInt64, inviteKey: String? = nil) async -> Escrow? {
        do {
            return try await service.escrow(id: id, inviteKey: inviteKey)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func open(_ url: URL) async {
        guard url.scheme == "escrow", url.host == "join",
              let id = UInt64(url.lastPathComponent)
        else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let key = query?.first { $0.name == "k" }?.value
        let joinKey = query?.first { $0.name == "j" }?.value
        guard var escrow = await escrow(id: id, inviteKey: key) else { return }
        if sameAddress(escrow.seller, myAddress) {
            errorMessage = "This is your own offer. Share the link with the buyer."
        } else if escrow.state != .created {
            errorMessage = "This offer is no longer available."
        } else if escrow.description == nil && escrow.hasTerms {
            errorMessage = "Couldn't load or verify this offer's terms. Check your connection and open the link again."
        } else if let joinKey, service.isInviteKey(joinKey, for: escrow) {
            escrow.joinKey = joinKey
            invite = escrow
        } else {
            errorMessage = "This invite link is incomplete. Ask the seller to share it again."
        }
    }

    func pay(_ escrow: Escrow) async -> Bool {
        guard let joinKey = escrow.joinKey else { return false }
        return await send { try await service.fund(id: escrow.id, joinKey: joinKey) } != nil
    }

    func createOffer(priceEth amountEth: String, description: String) async -> UInt64? {
        guard let wei = Wei.from(eth: amountEth) else {
            errorMessage = EscrowError.invalidAmount.localizedDescription
            return nil
        }
        let terms = description.trimmingCharacters(in: .whitespacesAndNewlines)
        var descriptionError: Error?
        let id = await send {
            let id = try await service.createOffer(priceWei: wei, terms: terms)
            if !terms.isEmpty {
                do {
                    try await service.saveDescription(terms, escrowId: id)
                } catch {
                    descriptionError = error
                }
            }
            return id
        }
        if let descriptionError {
            errorMessage = "Offer created, but its description couldn't be saved: \(descriptionError.localizedDescription)"
        }
        return id
    }

    @discardableResult
    func perform(_ action: EscrowAction, id: UInt64) async -> Bool {
        await send { try await service.perform(action, id: id) } != nil
    }

    @discardableResult
    func withdraw() async -> Bool {
        await send { try await service.withdraw() } != nil
    }

    @discardableResult
    func transfer(to address: String, amountEth: String) async -> Bool {
        guard let wei = Wei.from(eth: amountEth) else {
            errorMessage = EscrowError.invalidAmount.localizedDescription
            return false
        }
        let to = address.trimmingCharacters(in: .whitespacesAndNewlines)
        return await send { try await service.transfer(to: to, amountWei: wei) } != nil
    }

    private func send<T>(_ work: () async throws -> T) async -> T? {
        isSending = true
        defer { isSending = false }
        do {
            let result = try await work()
            await refresh()
            return result
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
