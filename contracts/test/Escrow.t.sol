// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Escrow} from "../src/Escrow.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

contract EscrowTest is Test {
    Escrow escrow;

    address arbiter = makeAddr("arbiter");
    address buyer = makeAddr("buyer");
    address seller = makeAddr("seller");
    address stranger = makeAddr("stranger");

    uint256 constant AMOUNT = 1 ether;
    bytes32 constant TERMS = keccak256("MacBook Pro 14, used");

    uint256 constant INVITE_PK = 0xA11CE;
    address inviteSigner = vm.addr(INVITE_PK);

    function setUp() public {
        escrow = new Escrow(arbiter);
        vm.deal(buyer, 100 ether);
        vm.deal(seller, 100 ether);
        vm.deal(stranger, 100 ether);
        vm.deal(arbiter, 100 ether);
    }

    // ---------------------------------------------------------------- helpers

    function _tx(uint256 id) internal view returns (Escrow.Transaction memory t) {
        (t.buyer, t.seller, t.amount, t.state, t.shipDeadline, t.confirmDeadline, t.inviteSigner, t.termsHash) =
            escrow.transactions(id);
    }

    // Digest built locally: calling inviteDigest() would use up vm.prank / vm.expectRevert.
    function _invite(uint256 id, address who, uint256 pk) internal view returns (bytes memory) {
        bytes32 digest =
            MessageHashUtils.toEthSignedMessageHash(keccak256(abi.encode(address(escrow), block.chainid, id, who)));
        (uint8 v, bytes32 r, bytes32 sig) = vm.sign(pk, digest);
        return abi.encodePacked(r, sig, v);
    }

    function _invite(uint256 id, address who) internal view returns (bytes memory) {
        return _invite(id, who, INVITE_PK);
    }

    function _offered() internal returns (uint256 id) {
        vm.prank(seller);
        id = escrow.createOffer(AMOUNT, inviteSigner, TERMS);
    }

    function _funded() internal returns (uint256 id) {
        id = _offered();
        bytes memory invite = _invite(id, buyer);
        vm.prank(buyer);
        escrow.fundEscrow{value: AMOUNT}(id, invite);
    }

    function _shipped() internal returns (uint256 id) {
        id = _funded();
        vm.prank(seller);
        escrow.markShipped(id);
    }

    function _disputed() internal returns (uint256 id) {
        id = _shipped();
        vm.prank(buyer);
        escrow.raiseDispute(id);
    }

    // ------------------------------------------------------------ constructor

    function test_constructor_setsArbiter() public view {
        assertEq(escrow.arbiter(), arbiter);
    }

    function test_constructor_revertsOnZeroArbiter() public {
        vm.expectRevert("arbiter is zero address");
        new Escrow(address(0));
    }

    // ------------------------------------------------------------ createOffer

    function test_createOffer_storesOfferWithoutFunds() public {
        vm.expectEmit(true, true, false, true);
        emit Escrow.OfferCreated(0, seller, AMOUNT);

        uint256 id = _offered();

        Escrow.Transaction memory t = _tx(id);
        assertEq(id, 0);
        assertEq(escrow.nextId(), 1);
        assertEq(t.buyer, address(0));
        assertEq(t.seller, seller);
        assertEq(t.amount, AMOUNT);
        assertEq(uint8(t.state), uint8(Escrow.State.Created));
        assertEq(t.shipDeadline, 0);
        assertEq(t.confirmDeadline, 0);
        assertEq(t.inviteSigner, inviteSigner);
        assertEq(t.termsHash, TERMS);
        assertEq(address(escrow).balance, 0);
    }

    function test_createOffer_incrementsIds() public {
        assertEq(_offered(), 0);
        assertEq(_offered(), 1);
        assertEq(escrow.nextId(), 2);
    }

    function test_createOffer_revertsOnZeroPrice() public {
        vm.prank(seller);
        vm.expectRevert("price must be positive");
        escrow.createOffer(0, inviteSigner, TERMS);
    }

    function test_createOffer_revertsForArbiter() public {
        vm.prank(arbiter);
        vm.expectRevert("arbiter cannot be a party");
        escrow.createOffer(AMOUNT, inviteSigner, TERMS);
    }

    function test_createOffer_revertsOnZeroInviteSigner() public {
        vm.prank(seller);
        vm.expectRevert("invite signer is zero address");
        escrow.createOffer(AMOUNT, address(0), TERMS);
    }

    // ------------------------------------------------------------- fundEscrow

    function test_inviteDigest_bindsContractChainIdAndBuyer() public view {
        assertEq(escrow.inviteDigest(7, buyer), keccak256(abi.encode(address(escrow), block.chainid, 7, buyer)));
        assertTrue(escrow.inviteDigest(7, buyer) != escrow.inviteDigest(7, stranger));
    }

    function test_fundEscrow_locksPriceAndStartsShipDeadline() public {
        uint256 id = _offered();
        bytes memory invite = _invite(id, buyer);
        uint256 deadline = block.timestamp + escrow.SHIP_TIMEOUT();

        vm.expectEmit(true, true, false, true);
        emit Escrow.EscrowFunded(id, buyer, deadline);
        vm.prank(buyer);
        escrow.fundEscrow{value: AMOUNT}(id, invite);

        Escrow.Transaction memory t = _tx(id);
        assertEq(t.buyer, buyer);
        assertEq(uint8(t.state), uint8(Escrow.State.Funded));
        assertEq(t.shipDeadline, deadline);
        assertEq(address(escrow).balance, AMOUNT);
    }

    function test_fundEscrow_shipDeadlineStartsOnPayment() public {
        uint256 id = _offered();
        vm.warp(block.timestamp + 6 days);
        bytes memory invite = _invite(id, buyer);
        vm.prank(buyer);
        escrow.fundEscrow{value: AMOUNT}(id, invite);
        assertEq(_tx(id).shipDeadline, block.timestamp + escrow.SHIP_TIMEOUT());
    }

    function test_fundEscrow_revertsWhenMissing() public {
        bytes memory invite = _invite(0, buyer);
        vm.prank(buyer);
        vm.expectRevert("escrow does not exist");
        escrow.fundEscrow{value: AMOUNT}(0, invite);
    }

    function test_fundEscrow_revertsWhenAlreadyFunded() public {
        uint256 id = _funded();
        bytes memory invite = _invite(id, stranger);
        vm.prank(stranger);
        vm.expectRevert("offer not open");
        escrow.fundEscrow{value: AMOUNT}(id, invite);
    }

    function test_fundEscrow_revertsWhenCancelled() public {
        uint256 id = _offered();
        vm.prank(seller);
        escrow.cancelEscrow(id);

        bytes memory invite = _invite(id, buyer);
        vm.prank(buyer);
        vm.expectRevert("offer not open");
        escrow.fundEscrow{value: AMOUNT}(id, invite);
    }

    function test_fundEscrow_revertsOnWrongAmount() public {
        uint256 id = _offered();
        bytes memory invite = _invite(id, buyer);
        vm.startPrank(buyer);
        vm.expectRevert("wrong amount");
        escrow.fundEscrow{value: AMOUNT - 1}(id, invite);
        vm.expectRevert("wrong amount");
        escrow.fundEscrow{value: AMOUNT + 1}(id, invite);
        vm.stopPrank();
    }

    function test_fundEscrow_revertsForSeller() public {
        uint256 id = _offered();
        bytes memory invite = _invite(id, seller);
        vm.prank(seller);
        vm.expectRevert("seller cannot be buyer");
        escrow.fundEscrow{value: AMOUNT}(id, invite);
    }

    function test_fundEscrow_revertsForArbiter() public {
        uint256 id = _offered();
        bytes memory invite = _invite(id, arbiter);
        vm.prank(arbiter);
        vm.expectRevert("arbiter cannot be a party");
        escrow.fundEscrow{value: AMOUNT}(id, invite);
    }

    function test_fundEscrow_revertsWithInviteForAnotherAddress() public {
        // Someone copies the buyer's signature from a pending transaction.
        uint256 id = _offered();
        bytes memory buyersInvite = _invite(id, buyer);
        vm.prank(stranger);
        vm.expectRevert("invalid invite");
        escrow.fundEscrow{value: AMOUNT}(id, buyersInvite);
    }

    function test_fundEscrow_revertsWithWrongInviteKey() public {
        uint256 id = _offered();
        bytes memory invite = _invite(id, stranger, 0xBAD);
        vm.prank(stranger);
        vm.expectRevert("invalid invite");
        escrow.fundEscrow{value: AMOUNT}(id, invite);
    }

    // ----------------------------------------------------------- cancelEscrow

    function test_cancelEscrow_withdrawsUnpaidOffer() public {
        uint256 id = _offered();

        vm.expectEmit(true, false, false, false);
        emit Escrow.OfferCancelled(id);
        vm.prank(seller);
        escrow.cancelEscrow(id);

        assertEq(uint8(_tx(id).state), uint8(Escrow.State.Cancelled));
        assertEq(escrow.pendingWithdrawals(seller), 0);
        assertEq(escrow.pendingWithdrawals(buyer), 0);
    }

    function test_cancelEscrow_refundsPaidOrderInFull() public {
        uint256 id = _funded();

        vm.expectEmit(true, false, false, false);
        emit Escrow.EscrowRefunded(id);
        vm.prank(seller);
        escrow.cancelEscrow(id);

        assertEq(uint8(_tx(id).state), uint8(Escrow.State.Refunded));
        assertEq(escrow.pendingWithdrawals(buyer), AMOUNT);
    }

    function test_cancelEscrow_revertsWhenMissing() public {
        vm.prank(seller);
        vm.expectRevert("escrow does not exist");
        escrow.cancelEscrow(0);
    }

    function test_cancelEscrow_revertsForNonSeller() public {
        uint256 id = _funded();
        vm.prank(buyer);
        vm.expectRevert("only seller can cancel");
        escrow.cancelEscrow(id);
    }

    function test_cancelEscrow_revertsAfterShipped() public {
        uint256 id = _shipped();
        vm.prank(seller);
        vm.expectRevert("can only cancel before shipping");
        escrow.cancelEscrow(id);
    }

    function test_cancelEscrow_revertsWhenAlreadyCancelled() public {
        uint256 id = _offered();
        vm.startPrank(seller);
        escrow.cancelEscrow(id);
        vm.expectRevert("can only cancel before shipping");
        escrow.cancelEscrow(id);
        vm.stopPrank();
    }

    // ------------------------------------------------------------ markShipped

    function test_markShipped_startsConfirmTimeout() public {
        uint256 id = _funded();
        uint256 expected = block.timestamp + escrow.CONFIRM_TIMEOUT();

        vm.expectEmit(true, false, false, true);
        emit Escrow.ItemShipped(id, expected);
        vm.prank(seller);
        escrow.markShipped(id);

        Escrow.Transaction memory t = _tx(id);
        assertEq(uint8(t.state), uint8(Escrow.State.Shipped));
        assertEq(t.confirmDeadline, expected);
    }

    function test_markShipped_revertsWhenMissing() public {
        vm.prank(seller);
        vm.expectRevert("escrow does not exist");
        escrow.markShipped(0);
    }

    function test_markShipped_revertsForNonSeller() public {
        uint256 id = _funded();
        vm.prank(buyer);
        vm.expectRevert("only seller can ship");
        escrow.markShipped(id);
    }

    function test_markShipped_revertsBeforePayment() public {
        uint256 id = _offered();
        vm.prank(seller);
        vm.expectRevert("escrow not in Funded state");
        escrow.markShipped(id);
    }

    function test_markShipped_revertsAfterDeadline() public {
        uint256 id = _funded();
        vm.warp(_tx(id).shipDeadline);
        vm.prank(seller);
        vm.expectRevert("ship deadline passed");
        escrow.markShipped(id);
    }

    function test_markShipped_revertsWhenAlreadyShipped() public {
        uint256 id = _shipped();
        vm.prank(seller);
        vm.expectRevert("escrow not in Funded state");
        escrow.markShipped(id);
    }

    // --------------------------------------------------------- confirmReceipt

    function test_confirmReceipt_paysSeller() public {
        uint256 id = _shipped();

        vm.expectEmit(true, false, false, false);
        emit Escrow.EscrowCompleted(id);
        vm.prank(buyer);
        escrow.confirmReceipt(id);

        assertEq(uint8(_tx(id).state), uint8(Escrow.State.Completed));
        assertEq(escrow.pendingWithdrawals(seller), AMOUNT);
        assertEq(escrow.pendingWithdrawals(buyer), 0);
    }

    function test_confirmReceipt_revertsWhenMissing() public {
        vm.prank(buyer);
        vm.expectRevert("escrow does not exist");
        escrow.confirmReceipt(0);
    }

    function test_confirmReceipt_revertsForNonBuyer() public {
        uint256 id = _shipped();
        vm.prank(seller);
        vm.expectRevert("only buyer can confirm");
        escrow.confirmReceipt(id);
    }

    function test_confirmReceipt_revertsWhenNotShipped() public {
        uint256 id = _funded();
        vm.prank(buyer);
        vm.expectRevert("escrow not in Shipped state");
        escrow.confirmReceipt(id);
    }

    // ---------------------------------------------------------- refundExpired

    function test_refundExpired_refundsAtDeadline() public {
        uint256 id = _funded();
        vm.warp(_tx(id).shipDeadline);

        vm.expectEmit(true, false, false, false);
        emit Escrow.EscrowRefunded(id);
        vm.prank(buyer);
        escrow.refundExpired(id);

        assertEq(uint8(_tx(id).state), uint8(Escrow.State.Refunded));
        assertEq(escrow.pendingWithdrawals(buyer), AMOUNT);
    }

    function test_refundExpired_revertsBeforeDeadline() public {
        uint256 id = _funded();
        vm.warp(_tx(id).shipDeadline - 1);
        vm.prank(buyer);
        vm.expectRevert("ship deadline not reached");
        escrow.refundExpired(id);
    }

    function test_refundExpired_revertsWhenMissing() public {
        vm.prank(buyer);
        vm.expectRevert("escrow does not exist");
        escrow.refundExpired(0);
    }

    function test_refundExpired_revertsForNonBuyer() public {
        uint256 id = _funded();
        vm.warp(_tx(id).shipDeadline);
        vm.prank(seller);
        vm.expectRevert("only buyer can claim refund");
        escrow.refundExpired(id);
    }

    function test_refundExpired_revertsAfterShipped() public {
        uint256 id = _shipped();
        vm.warp(_tx(id).shipDeadline);
        vm.prank(buyer);
        vm.expectRevert("escrow not in Funded state");
        escrow.refundExpired(id);
    }

    // ----------------------------------------------------------- autoComplete

    function test_autoComplete_paysSellerAtDeadline() public {
        uint256 id = _shipped();
        vm.warp(_tx(id).confirmDeadline);

        vm.expectEmit(true, false, false, false);
        emit Escrow.EscrowCompleted(id);
        vm.prank(seller);
        escrow.autoComplete(id);

        assertEq(uint8(_tx(id).state), uint8(Escrow.State.Completed));
        assertEq(escrow.pendingWithdrawals(seller), AMOUNT);
    }

    function test_autoComplete_revertsBeforeDeadline() public {
        uint256 id = _shipped();
        vm.warp(_tx(id).confirmDeadline - 1);
        vm.prank(seller);
        vm.expectRevert("confirm deadline not reached");
        escrow.autoComplete(id);
    }

    function test_autoComplete_revertsWhenMissing() public {
        vm.prank(seller);
        vm.expectRevert("escrow does not exist");
        escrow.autoComplete(0);
    }

    function test_autoComplete_revertsForNonSeller() public {
        uint256 id = _shipped();
        vm.warp(_tx(id).confirmDeadline);
        vm.prank(buyer);
        vm.expectRevert("only seller can auto-complete");
        escrow.autoComplete(id);
    }

    function test_autoComplete_revertsWhenDisputed() public {
        uint256 id = _disputed();
        vm.warp(_tx(id).confirmDeadline);
        vm.prank(seller);
        vm.expectRevert("escrow not in Shipped state");
        escrow.autoComplete(id);
    }

    // ----------------------------------------------------------- raiseDispute

    function test_raiseDispute_byBuyer() public {
        uint256 id = _shipped();

        vm.expectEmit(true, true, false, false);
        emit Escrow.DisputeRaised(id, buyer);
        vm.prank(buyer);
        escrow.raiseDispute(id);

        assertEq(uint8(_tx(id).state), uint8(Escrow.State.Disputed));
    }

    function test_raiseDispute_bySeller() public {
        uint256 id = _shipped();

        vm.expectEmit(true, true, false, false);
        emit Escrow.DisputeRaised(id, seller);
        vm.prank(seller);
        escrow.raiseDispute(id);

        assertEq(uint8(_tx(id).state), uint8(Escrow.State.Disputed));
    }

    function test_raiseDispute_revertsWhenMissing() public {
        vm.prank(buyer);
        vm.expectRevert("escrow does not exist");
        escrow.raiseDispute(0);
    }

    function test_raiseDispute_revertsForStranger() public {
        uint256 id = _shipped();
        vm.prank(stranger);
        vm.expectRevert("only parties can dispute");
        escrow.raiseDispute(id);
    }

    function test_raiseDispute_revertsForArbiter() public {
        uint256 id = _shipped();
        vm.prank(arbiter);
        vm.expectRevert("only parties can dispute");
        escrow.raiseDispute(id);
    }

    function test_raiseDispute_revertsBeforeShipped() public {
        uint256 id = _funded();
        vm.prank(buyer);
        vm.expectRevert("dispute only from Shipped");
        escrow.raiseDispute(id);
    }

    function test_raiseDispute_revertsAfterCompleted() public {
        uint256 id = _shipped();
        vm.startPrank(buyer);
        escrow.confirmReceipt(id);
        vm.expectRevert("dispute only from Shipped");
        escrow.raiseDispute(id);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- resolve

    function test_resolveForSeller_paysSeller() public {
        uint256 id = _disputed();

        vm.expectEmit(true, false, false, false);
        emit Escrow.EscrowCompleted(id);
        vm.prank(arbiter);
        escrow.resolveForSeller(id);

        assertEq(uint8(_tx(id).state), uint8(Escrow.State.Completed));
        assertEq(escrow.pendingWithdrawals(seller), AMOUNT);
        assertEq(escrow.pendingWithdrawals(arbiter), 0);
    }

    function test_resolveForBuyer_refundsBuyer() public {
        uint256 id = _disputed();

        vm.expectEmit(true, false, false, false);
        emit Escrow.EscrowRefunded(id);
        vm.prank(arbiter);
        escrow.resolveForBuyer(id);

        assertEq(uint8(_tx(id).state), uint8(Escrow.State.Refunded));
        assertEq(escrow.pendingWithdrawals(buyer), AMOUNT);
        assertEq(escrow.pendingWithdrawals(arbiter), 0);
    }

    function test_resolveSplit_creditsBothParties() public {
        uint256 id = _disputed();
        uint256 toSeller = 0.3 ether;

        vm.expectEmit(true, false, false, true);
        emit Escrow.DisputeSplit(id, toSeller, AMOUNT - toSeller);
        vm.prank(arbiter);
        escrow.resolveSplit(id, toSeller);

        assertEq(uint8(_tx(id).state), uint8(Escrow.State.Resolved));
        assertEq(escrow.pendingWithdrawals(seller), toSeller);
        assertEq(escrow.pendingWithdrawals(buyer), AMOUNT - toSeller);
        assertEq(escrow.pendingWithdrawals(arbiter), 0);
    }

    function test_resolveSplit_revertsWhenNotPartial() public {
        uint256 id = _disputed();
        vm.startPrank(arbiter);
        vm.expectRevert("split must be partial");
        escrow.resolveSplit(id, 0);
        vm.expectRevert("split must be partial");
        escrow.resolveSplit(id, AMOUNT);
        vm.stopPrank();
    }

    function test_resolve_revertsWhenMissing() public {
        vm.startPrank(arbiter);
        vm.expectRevert("escrow does not exist");
        escrow.resolveForSeller(0);
        vm.expectRevert("escrow does not exist");
        escrow.resolveForBuyer(0);
        vm.expectRevert("escrow does not exist");
        escrow.resolveSplit(0, 1);
        vm.stopPrank();
    }

    function test_resolve_revertsForParties() public {
        uint256 id = _disputed();

        vm.prank(seller);
        vm.expectRevert("only arbiter can resolve");
        escrow.resolveForSeller(id);

        vm.prank(buyer);
        vm.expectRevert("only arbiter can resolve");
        escrow.resolveForBuyer(id);

        vm.prank(seller);
        vm.expectRevert("only arbiter can resolve");
        escrow.resolveSplit(id, 1);
    }

    function test_resolve_revertsWhenNotDisputed() public {
        uint256 id = _shipped();
        vm.startPrank(arbiter);
        vm.expectRevert("escrow not disputed");
        escrow.resolveForSeller(id);
        vm.expectRevert("escrow not disputed");
        escrow.resolveForBuyer(id);
        vm.expectRevert("escrow not disputed");
        escrow.resolveSplit(id, 1);
        vm.stopPrank();
    }

    function test_resolve_cannotRunTwice() public {
        uint256 id = _disputed();
        vm.startPrank(arbiter);
        escrow.resolveForSeller(id);
        vm.expectRevert("escrow not disputed");
        escrow.resolveForBuyer(id);
        vm.stopPrank();
    }

    // --------------------------------------------------------------- withdraw

    function test_withdraw_transfersOwedBalance() public {
        uint256 id = _shipped();
        vm.prank(buyer);
        escrow.confirmReceipt(id);

        uint256 before = seller.balance;
        vm.expectEmit(true, false, false, true);
        emit Escrow.Withdrawn(seller, AMOUNT);
        vm.prank(seller);
        escrow.withdraw();

        assertEq(seller.balance, before + AMOUNT);
        assertEq(escrow.pendingWithdrawals(seller), 0);
        assertEq(address(escrow).balance, 0);
    }

    function test_withdraw_revertsWithNothingOwed() public {
        vm.prank(stranger);
        vm.expectRevert("nothing to withdraw");
        escrow.withdraw();
    }

    function test_withdraw_revertsOnSecondCall() public {
        uint256 id = _funded();
        vm.prank(seller);
        escrow.cancelEscrow(id);

        vm.startPrank(buyer);
        escrow.withdraw();
        vm.expectRevert("nothing to withdraw");
        escrow.withdraw();
        vm.stopPrank();
    }

    function test_withdraw_revertsWhenRecipientRejectsEth() public {
        Rejecter rejecter = new Rejecter(escrow);
        vm.deal(address(rejecter), AMOUNT);
        uint256 id = _offered();
        rejecter.fund(id, AMOUNT, _invite(id, address(rejecter)));
        vm.prank(seller);
        escrow.cancelEscrow(id);

        vm.expectRevert("transfer failed");
        rejecter.withdraw();
        assertEq(escrow.pendingWithdrawals(address(rejecter)), AMOUNT);
    }

    // --------------------------------------------------------------- security

    function test_reentrancy_cannotDrainOtherDeals() public {
        // A victim deal that the attacker must not be able to touch.
        _funded();

        Reentrant attacker = new Reentrant(escrow);
        vm.deal(address(attacker), AMOUNT);
        uint256 id = _offered();
        attacker.fund(id, AMOUNT, _invite(id, address(attacker)));
        vm.prank(seller);
        escrow.cancelEscrow(id); // refund owed to the attacker
        attacker.attack();

        assertTrue(attacker.reentryBlocked());
        assertEq(address(attacker).balance, AMOUNT);
        assertEq(address(escrow).balance, AMOUNT);
        assertEq(escrow.pendingWithdrawals(address(attacker)), 0);
    }

    function test_arbiter_cannotCollectFunds() public {
        uint256 a = _disputed();
        uint256 b = _disputed();
        uint256 c = _disputed();
        vm.startPrank(arbiter);
        escrow.resolveForSeller(a);
        escrow.resolveForBuyer(b);
        escrow.resolveSplit(c, 0.5 ether);

        assertEq(escrow.pendingWithdrawals(arbiter), 0);
        vm.expectRevert("nothing to withdraw");
        escrow.withdraw();
        vm.stopPrank();
    }

    function test_balance_matchesOwedPlusLocked() public {
        uint256 completed = _shipped();
        vm.prank(buyer);
        escrow.confirmReceipt(completed);

        uint256 refunded = _funded();
        vm.prank(seller);
        escrow.cancelEscrow(refunded);

        uint256 withdrawn = _offered();
        vm.prank(seller);
        escrow.cancelEscrow(withdrawn);

        _offered(); // open offer, no funds
        _funded(); // paid, not shipped
        _shipped(); // shipped
        uint256 disputed = _disputed();
        uint256 resolved = _disputed();
        vm.prank(arbiter);
        escrow.resolveForBuyer(resolved);
        uint256 split = _disputed();
        vm.prank(arbiter);
        escrow.resolveSplit(split, 0.25 ether);

        vm.prank(seller);
        escrow.withdraw();

        _assertSolvent();
        assertEq(uint8(_tx(disputed).state), uint8(Escrow.State.Disputed));
    }

    function _assertSolvent() internal view {
        uint256 locked;
        for (uint256 id; id < escrow.nextId(); id++) {
            Escrow.Transaction memory t = _tx(id);
            if (
                t.state == Escrow.State.Funded || t.state == Escrow.State.Shipped
                    || t.state == Escrow.State.Disputed
            ) {
                locked += t.amount;
            }
        }
        uint256 owed = escrow.pendingWithdrawals(buyer) + escrow.pendingWithdrawals(seller);
        assertEq(address(escrow).balance, owed + locked);
    }

    // ------------------------------------------------------------------- fuzz

    function testFuzz_happyPath_sellerReceivesExactAmount(uint96 amount) public {
        vm.assume(amount > 0);
        vm.deal(buyer, amount);

        vm.prank(seller);
        uint256 id = escrow.createOffer(amount, inviteSigner, TERMS);
        bytes memory invite = _invite(id, buyer);
        vm.prank(buyer);
        escrow.fundEscrow{value: amount}(id, invite);
        vm.prank(seller);
        escrow.markShipped(id);
        vm.prank(buyer);
        escrow.confirmReceipt(id);

        uint256 before = seller.balance;
        vm.prank(seller);
        escrow.withdraw();

        assertEq(seller.balance - before, amount);
        assertEq(buyer.balance, 0);
        assertEq(address(escrow).balance, 0);
    }

    function testFuzz_timeouts_respectDeadline(uint256 elapsed) public {
        elapsed = bound(elapsed, 0, 30 days);
        uint256 id = _funded();
        vm.warp(block.timestamp + elapsed);
        uint256 timeout = escrow.SHIP_TIMEOUT();

        vm.prank(buyer);
        if (elapsed < timeout) {
            vm.expectRevert("ship deadline not reached");
            escrow.refundExpired(id);
        } else {
            escrow.refundExpired(id);
            assertEq(escrow.pendingWithdrawals(buyer), AMOUNT);
        }
    }

    function testFuzz_split_neverCreatesOrLosesFunds(uint256 toSeller) public {
        toSeller = bound(toSeller, 1, AMOUNT - 1);
        uint256 id = _disputed();
        vm.prank(arbiter);
        escrow.resolveSplit(id, toSeller);

        assertEq(escrow.pendingWithdrawals(seller) + escrow.pendingWithdrawals(buyer), AMOUNT);
        _assertSolvent();
    }
}

// Buyer that tries to re-enter withdraw() from receive().
contract Reentrant {
    Escrow immutable escrow;
    bool public reentryBlocked;

    constructor(Escrow _escrow) {
        escrow = _escrow;
    }

    function fund(uint256 id, uint256 amount, bytes calldata invite) external {
        escrow.fundEscrow{value: amount}(id, invite);
    }

    function attack() external {
        escrow.withdraw();
    }

    receive() external payable {
        // ignore the revert so the outer withdraw still succeeds
        try escrow.withdraw() {} catch {
            reentryBlocked = true;
        }
    }
}

// Buyer without receive(), so every ETH transfer to it fails.
contract Rejecter {
    Escrow immutable escrow;

    constructor(Escrow _escrow) {
        escrow = _escrow;
    }

    function fund(uint256 id, uint256 amount, bytes calldata invite) external {
        escrow.fundEscrow{value: amount}(id, invite);
    }

    function withdraw() external {
        escrow.withdraw();
    }
}
