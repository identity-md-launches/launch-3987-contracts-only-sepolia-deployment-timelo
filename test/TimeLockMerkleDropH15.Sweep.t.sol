// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH15} from "../src/TimeLockMerkleDropH15.sol";
import {DropFixture} from "./utils/DropFixture.sol";

/// @dev Stands in for the owner as a contract wallet that calls back into the vault while being paid.
contract ReenteringOwner {
    TimeLockMerkleDropH15 private immutable VAULT;

    bool public bubble;
    uint256 public callbacks;
    bool public reentered;
    bytes public innerRevert;

    constructor(TimeLockMerkleDropH15 vault) {
        VAULT = vault;
    }

    function setBubble(bool value) external {
        bubble = value;
    }

    function sweepToSelf() external {
        VAULT.sweepAfterExpiry(payable(address(this)));
    }

    receive() external payable {
        ++callbacks;
        try VAULT.sweepAfterExpiry(payable(address(this))) {
            reentered = true;
        } catch (bytes memory reason) {
            innerRevert = reason;
            if (bubble) revert("refused");
        }
    }
}

/// @dev A recipient with no way to receive ETH.
contract RejectingRecipient {}

/// @notice Unit, fuzz and vm.warp tests of the optional ETH balance and `sweepAfterExpiry`.
contract TimeLockMerkleDropH15SweepTest is DropFixture {
    address payable internal treasury = payable(makeAddr("treasury"));
    address internal stranger = makeAddr("stranger");

    function setUp() public {
        _deployFixture();
    }

    function _fund(uint256 amount) internal {
        vm.deal(stranger, amount);
        vm.prank(stranger);
        (bool ok,) = address(live).call{value: amount}("");
        assertTrue(ok, "funding failed");
    }

    // ---------------------------------------------------------------------------------------------
    // Receiving ETH
    // ---------------------------------------------------------------------------------------------

    function test_Receive_AcceptsEthAndEmits() public {
        vm.deal(stranger, 3 ether);
        vm.expectEmit(true, true, true, true, address(live));
        emit TimeLockMerkleDropH15.EthReceived(stranger, 1 ether);
        vm.prank(stranger);
        (bool ok,) = address(live).call{value: 1 ether}("");
        assertTrue(ok);
        assertEq(address(live).balance, 1 ether);

        // Also after expiry: late deposits stay sweepable.
        vm.warp(EXPIRES_AT + 1);
        vm.prank(stranger);
        (ok,) = address(live).call{value: 2 ether}("");
        assertTrue(ok);
        assertEq(address(live).balance, 3 ether);
    }

    function test_Receive_UnknownSelectorsAreRejected() public {
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        (bool ok,) = address(live).call{value: 1 ether}(hex"deadbeef");
        assertFalse(ok, "there is no fallback");
        (ok,) = address(live).call(hex"deadbeef");
        assertFalse(ok, "there is no fallback");
    }

    // ---------------------------------------------------------------------------------------------
    // Gating: who
    // ---------------------------------------------------------------------------------------------

    function test_Sweep_RevertsForNonOwner_BeforeAndAfterExpiry() public {
        _fund(1 ether);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH15.NotOwner.selector);
        vm.prank(stranger);
        live.sweepAfterExpiry(payable(stranger));

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH15.NotOwner.selector);
        vm.prank(stranger);
        live.sweepAfterExpiry(payable(stranger));

        // Neither the deployer (this test) nor a recipient named by the owner earlier has any power.
        vm.expectRevert(TimeLockMerkleDropH15.NotOwner.selector);
        live.sweepAfterExpiry(payable(address(this)));
        vm.expectRevert(TimeLockMerkleDropH15.NotOwner.selector);
        vm.prank(treasury);
        live.sweepAfterExpiry(treasury);

        assertEq(address(live).balance, 1 ether);
    }

    function testFuzz_Sweep_NonOwnerAlwaysReverts(address caller, address payable to, uint64 timestamp) public {
        vm.assume(caller != OWNER);
        _fund(1 ether);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH15.NotOwner.selector);
        vm.prank(caller);
        live.sweepAfterExpiry(to);
        assertEq(address(live).balance, 1 ether);
    }

    // ---------------------------------------------------------------------------------------------
    // Gating: when (vm.warp)
    // ---------------------------------------------------------------------------------------------

    function test_Sweep_OwnerRevertsUntilExpiry() public {
        _fund(1 ether);

        // Before unlock.
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH15.NotYetExpired.selector);
        vm.prank(OWNER);
        live.sweepAfterExpiry(treasury);

        // While the window is open.
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH15.NotYetExpired.selector);
        vm.prank(OWNER);
        live.sweepAfterExpiry(treasury);

        // Last second of the window.
        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH15.NotYetExpired.selector);
        vm.prank(OWNER);
        live.sweepAfterExpiry(treasury);

        assertEq(address(live).balance, 1 ether);
        assertEq(treasury.balance, 0);
    }

    function test_Sweep_OwnerSucceedsExactlyAtExpiry() public {
        _fund(1 ether);
        vm.warp(EXPIRES_AT);

        vm.expectEmit(true, true, true, true, address(live));
        emit TimeLockMerkleDropH15.EthSwept(treasury, 1 ether);
        vm.prank(OWNER);
        live.sweepAfterExpiry(treasury);

        assertEq(address(live).balance, 0);
        assertEq(treasury.balance, 1 ether);
    }

    function test_Sweep_CanBeRepeatedForLateDeposits() public {
        _fund(1 ether);
        vm.warp(EXPIRES_AT + 1 days);
        vm.prank(OWNER);
        live.sweepAfterExpiry(treasury);

        _fund(0.5 ether);
        vm.warp(EXPIRES_AT + 400 days);
        vm.prank(OWNER);
        live.sweepAfterExpiry(treasury);

        assertEq(address(live).balance, 0);
        assertEq(treasury.balance, 1.5 ether);
    }

    function test_Sweep_ZeroBalanceIsAZeroValueTransfer() public {
        vm.warp(EXPIRES_AT);
        vm.expectEmit(true, true, true, true, address(live));
        emit TimeLockMerkleDropH15.EthSwept(treasury, 0);
        vm.prank(OWNER);
        live.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 0);
    }

    function test_Sweep_RevertsForZeroAddress() public {
        _fund(1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH15.ZeroAddress.selector);
        vm.prank(OWNER);
        live.sweepAfterExpiry(payable(address(0)));
        assertEq(address(live).balance, 1 ether);
    }

    function test_Sweep_RevertsWhenRecipientRefuses_AndFundsStayRecoverable() public {
        _fund(1 ether);
        vm.warp(EXPIRES_AT);
        address payable rejecting = payable(address(new RejectingRecipient()));

        vm.expectRevert(TimeLockMerkleDropH15.SweepFailed.selector);
        vm.prank(OWNER);
        live.sweepAfterExpiry(rejecting);
        assertEq(address(live).balance, 1 ether);

        // The failed attempt did not leave the reentrancy guard locked.
        vm.prank(OWNER);
        live.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 1 ether);
    }

    function test_Sweep_IsNotPayable() public {
        vm.warp(EXPIRES_AT);
        vm.deal(OWNER, 1 ether);
        vm.prank(OWNER);
        (bool ok,) = address(live).call{value: 1}(abi.encodeCall(live.sweepAfterExpiry, (treasury)));
        assertFalse(ok);
    }

    function testFuzz_Sweep_OwnerBeforeExpiryReverts(uint256 timestamp, uint96 amount) public {
        timestamp = bound(timestamp, 0, EXPIRES_AT - 1);
        _fund(amount);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH15.NotYetExpired.selector);
        vm.prank(OWNER);
        live.sweepAfterExpiry(treasury);
        assertEq(address(live).balance, amount);
    }

    function testFuzz_Sweep_AfterExpiryMovesExactlyTheBalance(uint256 timestamp, uint96 amount, uint256 recipientKey)
        public
    {
        timestamp = bound(timestamp, EXPIRES_AT, type(uint64).max);
        // A fresh externally owned account, so the transfer cannot be refused.
        address payable to = payable(vm.addr(
                bound(recipientKey, 1, 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364140)
            ));
        vm.assume(to != address(live) && to != stranger);
        uint256 before = to.balance;

        _fund(amount);
        vm.warp(timestamp);
        vm.expectEmit(true, true, true, true, address(live));
        emit TimeLockMerkleDropH15.EthSwept(to, amount);
        vm.prank(OWNER);
        live.sweepAfterExpiry(to);

        assertEq(address(live).balance, 0);
        assertEq(to.balance, before + amount);
    }

    // ---------------------------------------------------------------------------------------------
    // Claims and ETH are independent
    // ---------------------------------------------------------------------------------------------

    function test_Sweep_DoesNotTouchClaimRecords() public {
        bytes32[] memory proof = _proof(6);
        vm.deal(address(drop), 2 ether);
        vm.warp(UNLOCK_AT + 5);
        vm.prank(stranger);
        drop.claim(6, leaves[6], proof);
        assertEq(address(drop).balance, 2 ether, "claims pay nothing out");

        vm.warp(EXPIRES_AT);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(treasury);
        assertEq(treasury.balance, 2 ether);

        assertTrue(drop.isClaimed(6));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(6);
        assertEq(claimant, stranger);
        assertEq(leaf, leaves[6]);
        assertEq(claimedAt, UNLOCK_AT + 5);
    }

    // ---------------------------------------------------------------------------------------------
    // Reentrancy
    // ---------------------------------------------------------------------------------------------

    /// @dev Puts a contract wallet at the owner's address that re-enters `sweepAfterExpiry` from its
    /// receive function. Only the owner passes the caller check, so only the owner can reach the guard.
    function _installReenteringOwner() internal returns (ReenteringOwner wallet) {
        ReenteringOwner template = new ReenteringOwner(live);
        vm.etch(OWNER, address(template).code);
        wallet = ReenteringOwner(payable(OWNER));
    }

    function test_Sweep_ReentryIsBlockedByTheGuard() public {
        ReenteringOwner wallet = _installReenteringOwner();
        _fund(1 ether);
        vm.warp(EXPIRES_AT);

        wallet.sweepToSelf();

        assertEq(wallet.callbacks(), 1, "paid exactly once");
        assertFalse(wallet.reentered(), "re-entered");
        assertEq(wallet.innerRevert(), abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector));
        assertEq(address(live).balance, 0);
        assertEq(OWNER.balance, 1 ether);
    }

    function test_Sweep_ReentryThatBubblesUpFailsTheWholeSweep() public {
        ReenteringOwner wallet = _installReenteringOwner();
        wallet.setBubble(true);
        _fund(1 ether);
        vm.warp(EXPIRES_AT);

        vm.expectRevert(TimeLockMerkleDropH15.SweepFailed.selector);
        wallet.sweepToSelf();

        assertEq(address(live).balance, 1 ether);
        assertEq(OWNER.balance, 0);
    }
}
