//
//  RootView.swift
//  escrow
//

import SwiftUI

enum OnboardingRoute: Hashable {
    case recoveryPhrase(Mnemonic)
    case importWallet
}

struct RootView: View {
    @StateObject private var vm = WalletViewModel()
    @StateObject private var escrowVM = EscrowViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [OnboardingRoute] = []

    var body: some View {
        Group {
            if vm.isRestoring {
                restoreSplash
            } else if vm.hasWallet && !vm.isUnlocked {
                LockView(
                    symbolName: vm.biometricSymbol,
                    typeLabel: vm.biometricLabel,
                    onUnlock: { Task { await vm.unlock() } }
                )
            } else if vm.hasWallet {
                NavigationStack {
                    HomeView(onLogout: {
                        vm.logout()
                        path = []
                    })
                }
                .environmentObject(escrowVM)
                // Here, not on Home: pushing Detail would cancel Home's polling task.
                .task { await escrowVM.keepRefreshing() }
            } else {
                onboarding
            }
        }
        .tint(.brandTeal)
        .preferredColorScheme(.dark)
        .buttonStyle(FlatButtonStyle())
        .task { vm.restoreSession() }
        .task(id: vm.isUnlocked) { await vm.renewSessionIfExpired() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await vm.renewSessionIfExpired() } }
            if phase == .background { vm.lock() }
        }
        .sheet(isPresented: signingPresented) {
            if let message = vm.pendingSIWEMessage {
                SigningSheet(
                    message: message,
                    onSign: { try await vm.completeSignIn() },
                    onCancel: { vm.cancelSignIn() }
                )
            }
        }
        .onOpenURL { url in Task { await escrowVM.open(url) } }
        .alert("Something went wrong", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    private var restoreSplash: some View {
        ProgressView()
            .tint(.brandTeal)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.appBackground)
    }

    private var onboarding: some View {
        NavigationStack(path: $path) {
            WelcomeView(
                onCreate: {
                    Task {
                        if let mnemonic = await vm.createWallet() {
                            path.append(.recoveryPhrase(mnemonic))
                        }
                    }
                },
                onImport: { path.append(.importWallet) }
            )
            .navigationDestination(for: OnboardingRoute.self) { route in
                switch route {
                case .recoveryPhrase(let mnemonic):
                    RecoveryPhraseView(
                        mnemonic: mnemonic,
                        onContinue: { Task { await vm.prepareSignIn() } }
                    )
                    .navigationBarBackButtonHidden(true)
                case .importWallet:
                    ImportWalletView(onImport: vm.importWallet)
                        .navigationBarBackButtonHidden(true)
                }
            }
        }
    }

    private var signingPresented: Binding<Bool> {
        Binding(
            get: { vm.pendingSIWEMessage != nil },
            set: { if !$0 { vm.cancelSignIn() } }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )
    }
}

#Preview {
    RootView()
}
