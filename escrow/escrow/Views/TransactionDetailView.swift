//
//  TransactionDetailView.swift
//  escrow
//

import SwiftUI

private struct DetailAction: Identifiable {
    let action: EscrowAction
    let title: String
    let confirmation: String
    let icon: String
    var isDestructive = false
    var id: String { title }
}

struct TransactionDetailView: View {
    @EnvironmentObject private var vm: EscrowViewModel
    let escrow: Escrow

    private var steps: [String] {
        ["Created", "Funded", "Sent",
         [.refunded, .resolved, .cancelled].contains(transaction.state) ? transaction.state.label : "Completed"]
    }

    @State private var showingInviteLink = false
    @State private var pendingAction: DetailAction?

    private var transaction: Escrow {
        vm.escrows.first { $0.id == escrow.id } ?? escrow
    }

    private var isBuyer: Bool { transaction.isBuyer(vm.myAddress) }

    private var isOpen: Bool { transaction.state == .created }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                statusCard
                amountCard
                counterpartySection
                if let description = transaction.description {
                    descriptionSection(description)
                }
                if transaction.state == .disputed, let mail = transaction.arbiterMailURL {
                    arbiterContact(mail)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
        }
        .background(Color.appBackground)
        .navigationTitle("Transaction")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isBuyer && isOpen {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingInviteLink = true
                    } label: {
                        Image(systemName: "link")
                    }
                }
            }
        }
        .sheet(isPresented: $showingInviteLink) {
            JoinTransactionView(escrow: transaction)
        }
        .sheet(item: $pendingAction) { item in
            ConfirmSheet(
                icon: item.icon,
                title: "\(item.title)?",
                message: item.confirmation,
                confirmTitle: item.title,
                isDestructive: item.isDestructive,
                sendsTransaction: true,
                onConfirm: {
                    pendingAction = nil
                    Task { await vm.perform(item.action, id: transaction.id) }
                },
                onCancel: { pendingAction = nil }
            )
        }
        .escrowErrorAlert(vm)
        .safeAreaInset(edge: .bottom) {
            if primaryAction != nil || secondaryAction != nil {
                VStack(spacing: 12) {
                    if let primary = primaryAction {
                        Button {
                            pendingAction = primary
                        } label: {
                            Text(vm.isSending ? "Sending…" : primary.title)
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 17)
                        }
                        .background(
                            Color.brandTeal,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .shadow(color: Color.brandTeal.opacity(0.4), radius: 16, y: 4)
                    }

                    if let secondary = secondaryAction {
                        Button {
                            pendingAction = secondary
                        } label: {
                            Text(secondary.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(red: 0.90, green: 0.40, blue: 0.45))
                        }
                    }
                }
                .disabled(vm.isSending)
                .opacity(vm.isSending ? 0.6 : 1)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            }
        }
    }

    private var statusCard: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text("CURRENT STATUS")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(statusTitle)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(Color.brandTeal)
                Text(statusSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            stepper
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(
            Color.white.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private var stepper: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, label in
                if index > 0 {
                    Rectangle()
                        .fill(reached(index) && reached(index - 1) ? Color.brandTeal : Color.white.opacity(0.15))
                        .frame(height: 2)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 13)
                }
                VStack(spacing: 8) {
                    stepCircle(index: index)
                    Text(label)
                        .font(.caption)
                        .fontWeight(index == currentStep ? .semibold : .regular)
                        .foregroundStyle(index == currentStep ? .white : .secondary)
                        .fixedSize()
                }
            }
        }
    }

    private func stepCircle(index: Int) -> some View {
        ZStack {
            Circle()
                .fill(reached(index) ? Color.brandTeal : Color.white.opacity(0.15))
                .frame(width: 28, height: 28)
            if reached(index) && index < currentStep {
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
            } else if index == currentStep {
                Circle().fill(.white).frame(width: 10, height: 10)
            }
        }
    }

    // MARK: Amount

    private var amountCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            label("AMOUNT")
            HStack(alignment: .center) {
                Text("\(ethText(transaction.amountWei)) ETH")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                if [.funded, .shipped, .disputed].contains(transaction.state) {
                    securedBadge
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.white.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private var securedBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.fill").font(.caption2)
            Text("Secured").font(.subheadline.weight(.medium))
        }
        .foregroundStyle(Color.brandTeal)
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(Color.brandTeal.opacity(0.12), in: Capsule())
    }

    // MARK: Counterparty

    private var counterpartySection: some View {
        let other = transaction.counterparty(of: vm.myAddress)
        return VStack(alignment: .leading, spacing: 10) {
            label(isBuyer ? "SELLER" : "BUYER")
            HStack(spacing: 12) {
                AddressAvatar(address: other)
                VStack(alignment: .leading, spacing: 2) {
                    Text(other?.shortAddress ?? (isOpen ? "Waiting for a buyer" : "No buyer paid"))
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(other == nil && isOpen ? "Share the invite link so they can pay" : "Escrow #\(transaction.id)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(
                Color.white.opacity(0.04),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
    }

    private func arbiterContact(_ mail: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            label("ARBITER")
            Link(destination: mail) {
                HStack(spacing: 12) {
                    Image(systemName: "envelope")
                        .font(.title3)
                        .foregroundStyle(Color.brandTeal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Contact the arbiter")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("\(AppConfig.arbiterEmail) · describe the problem, add photos")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .background(
                    Color.white.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            }
        }
    }

    private func descriptionSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            label("DESCRIPTION")
            Text(text)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(
                    Color.white.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    // MARK: Derived

    // A cancelled offer skips Funded, a refund skips Sent.
    private func reached(_ index: Int) -> Bool {
        index <= currentStep
            && (index != 1 || transaction.buyer != nil)
            && (index != 2 || transaction.confirmDeadline != nil)
    }

    private var currentStep: Int {
        switch transaction.state {
        case .created: return 0
        case .funded: return 1
        case .shipped, .disputed: return 2
        case .completed, .refunded, .resolved, .cancelled: return 3
        }
    }

    private var statusTitle: String {
        transaction.state.label
    }

    private var statusSubtitle: String {
        switch transaction.state {
        case .created: return "Offer published. Waiting for the buyer to pay."
        case .funded: return "The buyer paid. The funds are locked until the item arrives; the seller ships next."
        case .shipped:
            guard let deadline = transaction.confirmDeadline else {
                return "The seller has shipped the item. Once it arrives, confirm receipt to release the funds."
            }
            let date = deadline.formatted(date: .abbreviated, time: .shortened)
            return isBuyer
                ? "The seller has shipped the item. Confirm receipt or report a problem by \(date); after that the seller can claim the funds."
                : "Shipped. The buyer has until \(date) to confirm receipt or report a problem."
        case .completed: return "The deal is complete. The funds were released to the seller."
        case .refunded: return "The funds were returned to the buyer."
        case .disputed: return "A dispute is under review by the arbiter."
        case .resolved: return "The arbiter split the funds between the buyer and the seller."
        case .cancelled: return "The seller withdrew the offer. No funds were moved."
        }
    }

    private func passed(_ deadline: Date?) -> Bool {
        deadline.map { $0 <= .now } ?? false
    }

    // Same conditions as the contract's require checks.
    private var primaryAction: DetailAction? {
        switch (transaction.state, isBuyer) {
        case (.created, false):
            return DetailAction(action: .cancel, title: "Cancel offer",
                                confirmation: "Nobody has paid yet. The invite link stops working.",
                                icon: "xmark.circle", isDestructive: true)
        case (.funded, true) where passed(transaction.shipDeadline):
            return DetailAction(action: .refundExpired, title: "Reclaim funds",
                                confirmation: "The seller missed the shipping deadline. Your funds come back to you.",
                                icon: "arrow.uturn.backward.circle")
        case (.funded, false) where !passed(transaction.shipDeadline):
            return DetailAction(action: .markShipped, title: "Mark as shipped",
                                confirmation: "The buyer then has 7 days to confirm receipt.",
                                icon: "shippingbox")
        case (.shipped, true):
            return DetailAction(action: .confirmReceipt, title: "Confirm receipt",
                                confirmation: "The funds go to the seller. This can't be undone.",
                                icon: "checkmark.seal")
        case (.shipped, false) where passed(transaction.confirmDeadline):
            return DetailAction(action: .autoComplete, title: "Release funds",
                                confirmation: "The buyer didn't confirm in time. The funds go to you.",
                                icon: "banknote")
        default:
            return nil
        }
    }

    private var secondaryAction: DetailAction? {
        switch (transaction.state, isBuyer) {
        case (.funded, false):
            return DetailAction(action: .cancel, title: "Cancel & refund the buyer",
                                confirmation: "The buyer gets the full amount back. This can't be undone.",
                                icon: "arrow.uturn.backward.circle", isDestructive: true)
        case (.shipped, _):
            return DetailAction(action: .raiseDispute, title: "Report a dispute",
                                confirmation: "The arbiter will decide who gets the funds. Then write to \(AppConfig.arbiterEmail) and describe what happened.",
                                icon: "exclamationmark.triangle", isDestructive: true)
        default:
            return nil
        }
    }
}

#Preview {
    NavigationStack {
        TransactionDetailView(escrow: Escrow(
            id: 7, buyer: "0x7F3a5b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e9E2b",
            seller: "0x4b2c5b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e11aF",
            amountWei: "820000000000000000", state: .shipped,
            shipDeadline: nil, confirmDeadline: nil
        ))
    }
    .environmentObject(EscrowViewModel())
    .preferredColorScheme(.dark)
}
