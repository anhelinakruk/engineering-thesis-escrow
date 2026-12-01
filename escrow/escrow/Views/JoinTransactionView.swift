//
//  JoinTransactionView.swift
//  escrow
//

import SwiftUI

struct JoinTransactionView: View {
    @EnvironmentObject private var vm: EscrowViewModel
    let escrow: Escrow
    var onPay: (() async -> Void)?
    @State private var confirmingPayment = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                invitationHeader
                amountCard
                protectionBanner
                if let terms = escrow.description {
                    termsSection(terms)
                }
                if onPay != nil {
                    Label(networkFeeNote, systemImage: "fuelpump")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Text("Offer #\(escrow.id) · created by \(escrow.seller.shortAddress)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
        }
        .background(Color.appBackground)
        .safeAreaInset(edge: .bottom) {
            Group {
                if onPay != nil {
                    Button {
                        confirmingPayment = true
                    } label: {
                        buttonLabel(vm.isSending ? "Paying…" : "Pay & lock funds")
                    }
                    .disabled(vm.isSending)
                } else {
                    ShareLink(item: escrow.inviteURL) {
                        buttonLabel("Share invite link")
                    }
                }
            }
            .background(
                Color.brandTeal,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .shadow(color: Color.brandTeal.opacity(0.4), radius: 16, y: 4)
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
        .sheet(isPresented: $confirmingPayment) {
            ConfirmSheet(
                icon: "lock.fill",
                title: "Pay \(ethText(escrow.amountWei)) ETH?",
                message: "The funds are locked in the contract, not sent to the seller, until you confirm receipt.",
                confirmTitle: "Pay & lock funds",
                sendsTransaction: true,
                onConfirm: {
                    confirmingPayment = false
                    Task { await onPay?() }
                },
                onCancel: { confirmingPayment = false }
            )
        }
    }

    private func buttonLabel(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 17)
    }

    private var invitationHeader: some View {
        VStack(spacing: 14) {
            Text("ESCROW OFFER")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.brandTeal)

            AddressAvatar(address: escrow.seller, size: 72)

            VStack(spacing: 4) {
                Text(escrow.seller.shortAddress)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                Text("offers you a secure purchase")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var amountCard: some View {
        VStack(spacing: 6) {
            Text("PRICE")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(ethText(escrow.amountWei)) ETH")
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 18)
        .background(
            Color.white.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private func termsSection(_ terms: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ITEM & TERMS")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(terms)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(
                    Color.white.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
        }
    }

    private var protectionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(Color.brandTeal)
                Text("How escrow protects you")
                    .font(.headline)
                    .foregroundStyle(Color.brandTeal)
            }
            Text("Your payment is locked in a smart contract, not sent to the seller. If the seller doesn't ship within 7 days, you can take it back. After shipping you have 7 days to confirm receipt or report a problem; after that the seller can claim the funds.")
                .font(.subheadline)
                .foregroundStyle(.white)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.brandTeal.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.brandTeal.opacity(0.6), lineWidth: 1)
        )
    }
}

#Preview {
    JoinTransactionView(escrow: Escrow(
        id: 7, buyer: nil, seller: "0x7F3a5b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e9E2b",
        amountWei: "820000000000000000", state: .created, shipDeadline: nil, confirmDeadline: nil
    ))
    .environmentObject(EscrowViewModel())
    .preferredColorScheme(.dark)
}
