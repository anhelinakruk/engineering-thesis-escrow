//
//  Config.swift
//  escrow
//

import Foundation

enum AppConfig {
    static var backendBaseURL: String {
        #if targetEnvironment(simulator)
        // not "localhost": it resolves to IPv6 first, the server listens on IPv4
        return "http://127.0.0.1:3000"
        #else
        // Mac's LAN IP when running on a device
        return "http://192.168.1.100:3000"
        #endif
    }

    enum Network {
        case anvil, sepolia
    }

    static let network: Network = .sepolia

    static let arbiterEmail = "arbiter@escrow.example"

    static var chainId: Int {
        switch network {
        case .anvil: return 31337
        case .sepolia: return 11155111
        }
    }

    static var rpcURL: String {
        switch network {
        case .anvil: return "http://127.0.0.1:8545"
        case .sepolia: return Secrets.sepoliaRPCURL
        }
    }

    static var escrowContract: String {
        switch network {
        case .anvil: return "0x5FbDB2315678afecb367f032d93F642f64180aa3"
        case .sepolia: return "0xdD72B3a21a7532862AB5beC4501AD683Dc0849D8"
        }
    }
}
