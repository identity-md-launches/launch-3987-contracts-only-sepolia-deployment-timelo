// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH15} from "../src/TimeLockMerkleDropH15.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {RefundingReceiver} from "./utils/RefundingReceiver.sol";

/// @dev One initial ETH budget funds the entire sequence. The model never reads
/// the vault's balance to decide how much a successful sweep should deliver.
contract CustodyHandler is Test {
    TimeLockMerkleDropH15 private immutable VAULT;
    address private immutable OWNER;
    uint256 private immutable EXPIRY;
    address payable private immutable TREASURY;
    address payable private immutable REFUNDER;

    uint256 public pending;
    uint256 public treasuryPaid;
    uint256 public receiverPaid;
    uint256 public callbacks;
    bool public unexpectedOutcome;

    constructor(
        TimeLockMerkleDropH15 vault,
        address owner,
        uint256 expiry,
        address payable treasury,
        RefundingReceiver receiver
    ) {
        VAULT = vault;
        OWNER = owner;
        EXPIRY = expiry;
        TREASURY = treasury;
        REFUNDER = payable(address(receiver));
    }

    function deposit(uint256 seed) external {
        uint256 available = address(this).balance;
        uint256 amount = bound(seed, 0, available < 1 ether ? available : 1 ether);
        (bool ok,) = address(VAULT).call{value: amount}("");
        if (ok) pending += amount;
        else unexpectedOutcome = true;
    }

    function advance(uint256 secondsForward) external {
        vm.warp(block.timestamp + bound(secondsForward, 1, 12 hours));
    }

    function sweep(bool asOwner, uint8 destination) external {
        // The handler has no receive function, so even a zero-value payment to it must fail.
        address payable[4] memory payees = [TREASURY, REFUNDER, payable(address(this)), payable(address(0))];
        address payable to = payees[destination % payees.length];
        bytes4 expectedError;
        if (!asOwner) expectedError = TimeLockMerkleDropH15.NotOwner.selector;
        else if (block.timestamp < EXPIRY) expectedError = TimeLockMerkleDropH15.NotYetExpired.selector;
        else if (to == address(0)) expectedError = TimeLockMerkleDropH15.ZeroAddress.selector;
        else if (to == address(this)) expectedError = TimeLockMerkleDropH15.SweepFailed.selector;

        // An intermediary must have no authority even when the owner originated the transaction.
        if (asOwner) vm.prank(OWNER);
        else vm.prank(address(this), OWNER);
        (bool ok, bytes memory result) = address(VAULT).call(abi.encodeCall(VAULT.sweepAfterExpiry, (to)));

        // The project allows handler reverts. Persist discrepancies for the invariant to report.
        if (expectedError != bytes4(0)) {
            if (ok || result.length != 4 || bytes4(result) != expectedError) unexpectedOutcome = true;
        } else if (!ok) {
            unexpectedOutcome = true;
        } else if (to == TREASURY) {
            treasuryPaid += pending;
            pending = 0;
        } else {
            ++callbacks;
            receiverPaid += pending - pending / 2;
            pending /= 2;
        }
    }
}

/// @notice Exercise the unmodified vault with failed payments, callback deposits and retries.
contract TimeLockMerkleDropH15CustodyTest is DropFixture {
    uint256 private constant BUDGET = 100 ether;
    address payable private treasury = payable(makeAddr("custody treasury"));
    RefundingReceiver private receiver;
    CustodyHandler private handler;

    function setUp() public {
        live = new TimeLockMerkleDropH15();
        receiver = new RefundingReceiver();
        handler = new CustodyHandler(live, OWNER, EXPIRES_AT, treasury, receiver);
        targetContract(address(handler));
        vm.deal(address(handler), BUDGET);
        vm.warp(EXPIRES_AT - 1);
        handler.deposit(1 wei);
    }

    /// forge-config: default.invariant.runs = 128
    function invariant_OnlyAuthorizedPaymentsChangeCustody() public view {
        assertFalse(handler.unexpectedOutcome(), "unexpected sweep or deposit result");
        assertEq(address(live).balance, handler.pending(), "vault");
        assertEq(treasury.balance, handler.treasuryPaid(), "treasury");
        assertEq(address(receiver).balance, handler.receiverPaid(), "net payment");
        assertEq(receiver.receipts(), handler.callbacks(), "callback count");
        assertEq(
            address(handler).balance + address(live).balance + treasury.balance + address(receiver).balance, BUDGET
        );
    }

    /// @dev The owner can recover every remaining wei after any sequence, including a failed last payment.
    function afterInvariant() public {
        if (block.timestamp < EXPIRES_AT) vm.warp(EXPIRES_AT);
        uint256 due = handler.pending();
        uint256 beforeBalance = treasury.balance;
        vm.prank(OWNER);
        live.sweepAfterExpiry(treasury);
        assertEq(address(live).balance, 0);
        assertEq(treasury.balance, beforeBalance + due);
    }

    function test_PartialRefundSurvivesRejectionAndCanBeSweptWithLateDeposits() public {
        handler.deposit(4 wei);
        handler.sweep(true, 0); // too early
        handler.advance(1);
        handler.sweep(false, 0); // owner is tx.origin only
        handler.sweep(true, 1); // 5 wei out, 2 wei back
        handler.sweep(true, 2); // failed payment
        handler.sweep(true, 3); // zero address
        invariant_OnlyAuthorizedPaymentsChangeCustody();
        assertEq(address(live).balance, 2 wei);
        assertEq(address(receiver).balance, 3 wei);

        handler.deposit(1 wei);
        handler.sweep(true, 0);
        handler.sweep(true, 2); // even an empty payment is refused
        invariant_OnlyAuthorizedPaymentsChangeCustody();
        assertEq(treasury.balance, 3 wei);
        assertEq(address(live).balance, 0);
    }
}
