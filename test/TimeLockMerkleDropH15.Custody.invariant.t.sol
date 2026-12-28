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
    uint256 private immutable UNLOCK;
    uint256 private immutable EXPIRY;
    bytes32 private immutable ROOT;
    address payable private immutable TREASURY;
    address payable private immutable REFUNDER;

    uint256 public pending;
    uint256 public treasuryPaid;
    uint256 public receiverPaid;
    uint256 public callbacks;
    bool public unexpectedOutcome;

    /// @dev Both ends of a bitmap word, its neighbours, and the last possible index.
    uint256[5] public indices = [uint256(0), 1, 255, 256, type(uint256).max];
    uint256 public claims;
    mapping(uint256 index => address) public claimantOf;
    mapping(uint256 index => uint256) public claimedAtOf;

    constructor(
        TimeLockMerkleDropH15 vault,
        address owner,
        uint256 unlock,
        uint256 expiry,
        bytes32 root,
        address payable treasury,
        RefundingReceiver receiver
    ) {
        VAULT = vault;
        OWNER = owner;
        UNLOCK = unlock;
        EXPIRY = expiry;
        ROOT = root;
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

    /// @dev The brief's proof check is OpenZeppelin's, where the empty proof verifies exactly the root. That is
    /// the only claim that can succeed on the unmodified bytecode without the requester's leaves.
    function claim(uint256 slot, uint256 actorSeed, uint8 input) external {
        uint256 index = indices[slot % indices.length];
        address actor = address(uint160(bound(actorSeed, 0x1000, 0x1003)));
        // Root alone (twice as likely), a near miss of the root, or the root with a superfluous sibling.
        bytes32 leaf = input % 4 == 2 ? ROOT ^ bytes32(uint256(1)) : ROOT;
        bytes32[] memory proof = new bytes32[](input % 4 == 3 ? 1 : 0);

        bytes4 expectedError;
        if (block.timestamp < UNLOCK) expectedError = TimeLockMerkleDropH15.NotYetUnlocked.selector;
        else if (block.timestamp >= EXPIRY) expectedError = TimeLockMerkleDropH15.DropExpired.selector;
        else if (claimantOf[index] != address(0)) expectedError = TimeLockMerkleDropH15.AlreadyClaimed.selector;
        else if (input % 4 > 1) expectedError = TimeLockMerkleDropH15.InvalidProof.selector;

        vm.prank(actor);
        (bool ok, bytes memory result) = address(VAULT).call(abi.encodeCall(VAULT.claim, (index, leaf, proof)));
        if (expectedError != bytes4(0)) {
            if (ok || result.length != 4 || bytes4(result) != expectedError) unexpectedOutcome = true;
        } else if (!ok) {
            unexpectedOutcome = true;
        } else {
            ++claims;
            claimantOf[index] = actor;
            claimedAtOf[index] = block.timestamp;
        }
    }

    function indexCount() external view returns (uint256) {
        return indices.length;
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

/// @notice Exercise the unmodified vault with claims, failed payments, callback deposits and retries.
contract TimeLockMerkleDropH15CustodyTest is DropFixture {
    uint256 private constant BUDGET = 100 ether;
    address payable private treasury = payable(makeAddr("custody treasury"));
    RefundingReceiver private receiver;
    CustodyHandler private handler;

    function setUp() public {
        live = new TimeLockMerkleDropH15();
        receiver = new RefundingReceiver();
        handler = new CustodyHandler(live, OWNER, UNLOCK_AT, EXPIRES_AT, LIVE_ROOT, treasury, receiver);
        targetContract(address(handler));
        vm.deal(address(handler), BUDGET);
        // Early enough that one run can cross the unlock, the window and the expiry.
        vm.warp(UNLOCK_AT - 6 hours);
        handler.deposit(1 wei);
    }

    /// forge-config: default.invariant.runs = 128
    function invariant_OnlyAuthorizedPaymentsChangeCustody() public view {
        assertFalse(handler.unexpectedOutcome(), "unexpected claim, sweep or deposit result");
        assertEq(address(live).balance, handler.pending(), "vault");
        assertEq(treasury.balance, handler.treasuryPaid(), "treasury");
        assertEq(address(receiver).balance, handler.receiverPaid(), "net payment");
        assertEq(receiver.receipts(), handler.callbacks(), "callback count");
        assertEq(
            address(handler).balance + address(live).balance + treasury.balance + address(receiver).balance, BUDGET
        );
    }

    /// forge-config: default.invariant.runs = 128
    function invariant_ClaimsAreWrittenOnceAndSurviveSweeps() public view {
        uint256 claimed;
        for (uint256 i; i < handler.indexCount(); ++i) {
            uint256 index = handler.indices(i);
            address expected = handler.claimantOf(index);
            (address claimant, bytes32 leaf, uint64 claimedAt) = live.claimRecord(index);
            assertEq(claimant, expected, "claimant");
            assertEq(claimedAt, handler.claimedAtOf(index), "claimedAt");
            assertEq(leaf, expected == address(0) ? bytes32(0) : LIVE_ROOT, "leaf");
            assertEq(live.isClaimed(index), expected != address(0), "bitmap");
            if (expected != address(0)) ++claimed;
        }
        assertEq(claimed, handler.claims(), "an index was claimed twice");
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
        invariant_ClaimsAreWrittenOnceAndSurviveSweeps();
    }

    /// @dev Walk every phase once, so the claim half of the handler is known to reach both outcomes.
    function test_ClaimsOnProductionBytecodeAreIndependentOfCustody() public {
        handler.claim(0, 0, 0); // locked
        assertEq(handler.claims(), 0);

        vm.warp(UNLOCK_AT);
        handler.claim(0, 0, 2); // near miss
        handler.claim(0, 0, 3); // superfluous sibling
        assertEq(handler.claims(), 0);
        handler.claim(0, 0, 0);
        handler.claim(0, 1, 0); // duplicate
        handler.sweep(true, 0); // window still open
        vm.warp(EXPIRES_AT - 1);
        handler.claim(4, 1, 0);
        assertEq(handler.claims(), 2);

        vm.warp(EXPIRES_AT);
        handler.claim(1, 1, 0); // expired
        handler.sweep(true, 0);
        assertEq(handler.claims(), 2);
        assertEq(treasury.balance, 1 wei);
        assertEq(live.claimedBitMapWord(0), 1);
        assertEq(live.claimedBitMapWord(type(uint256).max >> 8), uint256(1) << 255);
        invariant_OnlyAuthorizedPaymentsChangeCustody();
        invariant_ClaimsAreWrittenOnceAndSurviveSweeps();
    }

    function test_PartialRefundSurvivesRejectionAndCanBeSweptWithLateDeposits() public {
        vm.warp(EXPIRES_AT - 1);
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
