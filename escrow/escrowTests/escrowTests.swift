//
//  escrowTests.swift
//  escrowTests
//
//  Created by Anhelina  on 21/06/2026.
//

import XCTest
import AlloySwift
@testable import escrow

final class escrowTests: XCTestCase {

    func testWeiFromEth() {
        XCTAssertEqual(Wei.from(eth: "1"), "1000000000000000000")
        XCTAssertEqual(Wei.from(eth: "0.5"), "500000000000000000")
        XCTAssertEqual(Wei.from(eth: "0,82"), "820000000000000000")
        XCTAssertEqual(Wei.from(eth: "0.000000000000000001"), "1")
        XCTAssertEqual(Wei.from(eth: "123456.123456789012345678"), "123456123456789012345678")
        XCTAssertNil(Wei.from(eth: ""))
        XCTAssertNil(Wei.from(eth: "0"))
        XCTAssertNil(Wei.from(eth: "-1"))
        XCTAssertNil(Wei.from(eth: "abc"))
        XCTAssertNil(Wei.from(eth: "0.0000000000000000001"))
        // Decimal(string:) alone would accept these by parsing a prefix.
        XCTAssertNil(Wei.from(eth: "0.5.1"))
        XCTAssertNil(Wei.from(eth: "0,5,1"))
        XCTAssertNil(Wei.from(eth: "12abc"))
        XCTAssertNil(Wei.from(eth: "1e5"))
        XCTAssertEqual(Wei.from(eth: ",5"), "500000000000000000")
    }

    func testTermsAreLimitedLikeTheServerCounts() {
        let family = "👨‍👩‍👧" // one visible character, five Unicode scalars
        let long = String(repeating: family, count: 101)
        XCTAssertEqual(Terms.limited(long).unicodeScalars.count, 500)
        XCTAssertEqual(Terms.limited("MacBook"), "MacBook")
    }

    func testArbiterMailNamesTheEscrow() {
        let escrow = Escrow(id: 4, buyer: nil, seller: "0x1", amountWei: "1", state: .disputed,
                            shipDeadline: nil, confirmDeadline: nil)
        let url = escrow.arbiterMailURL
        XCTAssertEqual(url?.scheme, "mailto")
        XCTAssertTrue(url?.absoluteString.hasPrefix("mailto:\(AppConfig.arbiterEmail)?subject=Escrow") ?? false)
        XCTAssertTrue(url?.absoluteString.contains("%234") ?? false)
    }

    func testSIWEMessageHasTheFieldsTheServerChecks() {
        let message = SIWEMessage(domain: "127.0.0.1:3000", address: "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266",
                                  statement: "Sign in to Escrow", uri: "http://127.0.0.1:3000", version: "1",
                                  chainId: 11155111, nonce: "qMJaOZ9PBqPgVj5j4",
                                  issuedAt: Date(timeIntervalSince1970: 1_800_000_000)).format()
        XCTAssertTrue(message.hasPrefix("127.0.0.1:3000 wants you to sign in"))
        XCTAssertTrue(message.contains("Issued At: 2027-01-15T08:00:00Z"))
        XCTAssertTrue(message.contains("Expiration Time: 2027-01-15T08:05:00Z"))
    }

    func testOfferWithTermsIsRecognised() {
        var escrow = Escrow(id: 1, buyer: nil, seller: "0x1", amountWei: "1", state: .created,
                            shipDeadline: nil, confirmDeadline: nil)
        escrow.termsHash = "0x" + String(repeating: "0", count: 64)
        XCTAssertFalse(escrow.hasTerms)
        escrow.termsHash = "0x" + String(repeating: "0", count: 63) + "a"
        XCTAssertTrue(escrow.hasTerms)
    }

    func testPastedPhraseIsNormalized() {
        XCTAssertEqual(AlloyWalletService.words(of: "  Apple\nbanana   CHERRY "), ["apple", "banana", "cherry"])
    }

    func testWeiToEth() {
        XCTAssertEqual(Wei.toEth("500000000000000000"), Decimal(string: "0.5"))
        XCTAssertEqual(Wei.toEth("0"), 0)
    }

    func testRevertReasonIsExtracted() {
        let error = AlloyError.ProviderError(
            message: "server returned an error response: error code 3: execution reverted: only buyer can confirm, data: \"0x08c3\""
        )
        XCTAssertEqual(AlloyEscrowService.reason(error), "only buyer can confirm")
        XCTAssertEqual(AlloyEscrowService.reason(.UrlError(message: "bad url")), "bad url")
        // Real text from Sepolia when the amount plus fee exceeds the balance.
        XCTAssertEqual(
            AlloyEscrowService.reason(.ProviderError(message: "server returned an error response: error code -32003: EVM error: OutOfFunds")),
            "Not enough ETH in your wallet to cover this amount plus the network fee."
        )
        // Real text from Rust when the RPC node is down or unresolvable.
        XCTAssertEqual(
            AlloyEscrowService.reason(.ProviderError(message: "error sending request for url (http://127.0.0.1:8545/)")),
            "Can't reach the Ethereum network. Check your internet connection and try again."
        )
    }

    func testJWTRenewal() {
        // {"alg":"HS256","typ":"JWT"} . {"exp":1700000000,"sub":"user:x"} . signature
        let token = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjE3MDAwMDAwMDAsInN1YiI6InVzZXI6eCJ9.sig"
        let expiry = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(JWT.expiry(of: token), expiry)
        XCTAssertFalse(JWT.needsRenewal(token, now: expiry.addingTimeInterval(-3600)))
        XCTAssertTrue(JWT.needsRenewal(token, now: expiry.addingTimeInterval(-30)))
        XCTAssertTrue(JWT.needsRenewal(token, now: expiry.addingTimeInterval(3600)))
        XCTAssertTrue(JWT.needsRenewal("not-a-jwt"))
    }

    func testInviteURLCarriesKey() {
        var escrow = Escrow(id: 7, buyer: nil, seller: "0xabc", amountWei: "1",
                            state: .created, shipDeadline: nil, confirmDeadline: nil)
        XCTAssertEqual(escrow.inviteURL.absoluteString, "escrow://join/7")

        escrow.inviteKey = "qMJaOZ9PBqPgVj5j4"
        let url = escrow.inviteURL
        XCTAssertEqual(url.absoluteString, "escrow://join/7?k=qMJaOZ9PBqPgVj5j4")
        XCTAssertEqual(url.host, "join")
        XCTAssertEqual(url.lastPathComponent, "7")

        // j: invite key the buyer pays with
        escrow.joinKey = "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d"
        XCTAssertEqual(
            escrow.inviteURL.absoluteString,
            "escrow://join/7?k=qMJaOZ9PBqPgVj5j4&j=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d"
        )
    }
}
