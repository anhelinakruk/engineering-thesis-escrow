// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

contract Escrow is ReentrancyGuard {
    enum State {
        Created,
        Funded,
        Shipped,
        Completed,
        Disputed,
        Refunded,
        Resolved,
        Cancelled
    }

    struct Transaction {
        address buyer;
        address seller;
        uint256 amount;
        State state;
        uint256 shipDeadline;
        uint256 confirmDeadline;
        // address of the key from the invite link
        address inviteSigner;
        // keccak256 of the off-chain description
        bytes32 termsHash;
    }

    address public immutable arbiter;

    mapping(uint256 => Transaction) public transactions;

    uint256 public nextId;

    mapping(address => uint256) public pendingWithdrawals;

    uint256 public constant SHIP_TIMEOUT = 7 days;

    uint256 public constant CONFIRM_TIMEOUT = 7 days;

    event OfferCreated(uint256 indexed id, address indexed seller, uint256 amount);

    event EscrowFunded(uint256 indexed id, address indexed buyer, uint256 shipDeadline);

    event OfferCancelled(uint256 indexed id);

    event ItemShipped(uint256 indexed id, uint256 confirmDeadline);

    event EscrowCompleted(uint256 indexed id);

    event EscrowRefunded(uint256 indexed id);

    event DisputeRaised(uint256 indexed id, address indexed by);

    event DisputeSplit(uint256 indexed id, uint256 toSeller, uint256 toBuyer);

    event Withdrawn(address indexed who, uint256 amount);

    constructor(address _arbiter) {
        require(_arbiter != address(0), "arbiter is zero address");
        arbiter = _arbiter;
    }

    function createOffer(uint256 _price, address _inviteSigner, bytes32 _termsHash) external returns (uint256 id) {
        require(_price > 0, "price must be positive");
        require(msg.sender != arbiter, "arbiter cannot be a party");
        require(_inviteSigner != address(0), "invite signer is zero address");

        id = nextId;
        transactions[id] = Transaction({
            buyer: address(0),
            seller: msg.sender,
            amount: _price,
            state: State.Created,
            shipDeadline: 0,
            confirmDeadline: 0,
            inviteSigner: _inviteSigner,
            termsHash: _termsHash
        });
        nextId++;

        emit OfferCreated(id, msg.sender, _price);
    }

    // Includes the buyer's address, so a copied signature is useless to anyone else.
    function inviteDigest(uint256 _id, address _buyer) public view returns (bytes32) {
        return keccak256(abi.encode(address(this), block.chainid, _id, _buyer));
    }

    function fundEscrow(uint256 _id, bytes calldata _invite) external payable {
        require(_id < nextId, "escrow does not exist");

        Transaction storage t = transactions[_id];
        require(t.state == State.Created, "offer not open");
        require(msg.value == t.amount, "wrong amount");
        require(msg.sender != t.seller, "seller cannot be buyer");
        require(msg.sender != arbiter, "arbiter cannot be a party");
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(inviteDigest(_id, msg.sender));
        require(ECDSA.recover(digest, _invite) == t.inviteSigner, "invalid invite");

        t.buyer = msg.sender;
        t.state = State.Funded;
        t.shipDeadline = block.timestamp + SHIP_TIMEOUT;

        emit EscrowFunded(_id, msg.sender, t.shipDeadline);
    }

    function cancelEscrow(uint256 _id) external {
        require(_id < nextId, "escrow does not exist");

        Transaction storage t = transactions[_id];
        require(msg.sender == t.seller, "only seller can cancel");

        if (t.state == State.Created) {
            t.state = State.Cancelled;
            emit OfferCancelled(_id);
        } else {
            require(t.state == State.Funded, "can only cancel before shipping");
            t.state = State.Refunded;
            pendingWithdrawals[t.buyer] += t.amount;
            emit EscrowRefunded(_id);
        }
    }

    function markShipped(uint256 _id) external {
        require(_id < nextId, "escrow does not exist");

        Transaction storage t = transactions[_id];
        require(msg.sender == t.seller, "only seller can ship");
        require(t.state == State.Funded, "escrow not in Funded state");
        require(block.timestamp < t.shipDeadline, "ship deadline passed");

        t.state = State.Shipped;
        t.confirmDeadline = block.timestamp + CONFIRM_TIMEOUT;

        emit ItemShipped(_id, t.confirmDeadline);
    }

    function confirmReceipt(uint256 _id) external {
        require(_id < nextId, "escrow does not exist");

        Transaction storage t = transactions[_id];
        require(msg.sender == t.buyer, "only buyer can confirm");
        require(t.state == State.Shipped, "escrow not in Shipped state");

        t.state = State.Completed;
        pendingWithdrawals[t.seller] += t.amount;

        emit EscrowCompleted(_id);
    }

    function refundExpired(uint256 _id) external {
        require(_id < nextId, "escrow does not exist");

        Transaction storage t = transactions[_id];
        require(msg.sender == t.buyer, "only buyer can claim refund");
        require(t.state == State.Funded, "escrow not in Funded state");
        require(block.timestamp >= t.shipDeadline, "ship deadline not reached");

        t.state = State.Refunded;
        pendingWithdrawals[t.buyer] += t.amount;

        emit EscrowRefunded(_id);
    }

    function autoComplete(uint256 _id) external {
        require(_id < nextId, "escrow does not exist");

        Transaction storage t = transactions[_id];
        require(msg.sender == t.seller, "only seller can auto-complete");
        require(t.state == State.Shipped, "escrow not in Shipped state");
        require(block.timestamp >= t.confirmDeadline, "confirm deadline not reached");

        t.state = State.Completed;
        pendingWithdrawals[t.seller] += t.amount;

        emit EscrowCompleted(_id);
    }

    function raiseDispute(uint256 _id) external {
        require(_id < nextId, "escrow does not exist");

        Transaction storage t = transactions[_id];
        require(msg.sender == t.buyer || msg.sender == t.seller, "only parties can dispute");
        require(t.state == State.Shipped, "dispute only from Shipped");

        t.state = State.Disputed;

        emit DisputeRaised(_id, msg.sender);
    }

    function resolveForSeller(uint256 _id) external {
        require(_id < nextId, "escrow does not exist");

        Transaction storage t = transactions[_id];
        require(msg.sender == arbiter, "only arbiter can resolve");
        require(t.state == State.Disputed, "escrow not disputed");

        t.state = State.Completed;
        pendingWithdrawals[t.seller] += t.amount;

        emit EscrowCompleted(_id);
    }

    function resolveForBuyer(uint256 _id) external {
        require(_id < nextId, "escrow does not exist");

        Transaction storage t = transactions[_id];
        require(msg.sender == arbiter, "only arbiter can resolve");
        require(t.state == State.Disputed, "escrow not disputed");

        t.state = State.Refunded;
        pendingWithdrawals[t.buyer] += t.amount;

        emit EscrowRefunded(_id);
    }

    function resolveSplit(uint256 _id, uint256 _toSeller) external {
        require(_id < nextId, "escrow does not exist");

        Transaction storage t = transactions[_id];
        require(msg.sender == arbiter, "only arbiter can resolve");
        require(t.state == State.Disputed, "escrow not disputed");
        require(_toSeller > 0 && _toSeller < t.amount, "split must be partial");

        uint256 toBuyer = t.amount - _toSeller;
        t.state = State.Resolved;
        pendingWithdrawals[t.seller] += _toSeller;
        pendingWithdrawals[t.buyer] += toBuyer;

        emit DisputeSplit(_id, _toSeller, toBuyer);
    }

    function withdraw() external nonReentrant {
        uint256 amount = pendingWithdrawals[msg.sender];
        require(amount > 0, "nothing to withdraw");

        // Zeroed before the transfer (checks-effects-interactions).
        pendingWithdrawals[msg.sender] = 0;

        (bool ok, ) = msg.sender.call{value: amount}("");
        require(ok, "transfer failed");

        emit Withdrawn(msg.sender, amount);
    }
}
