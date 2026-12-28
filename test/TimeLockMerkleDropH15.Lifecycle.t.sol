// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {TimeLockMerkleDropH15} from "../src/TimeLockMerkleDropH15.sol";
import {DropFixture} from "./utils/DropFixture.sol";

contract TimeLockMerkleDropH15LifecycleTest is DropFixture {
    address private alice = makeAddr("first claimant");
    address private bob = makeAddr("second claimant");

    function setUp() public {
        vm.chainId(11_155_111);
        _deployFixture();
    }

    function test_TwoClaimantsAcrossTheWindowAndSweep() public {
        bytes32[] memory first = _proof(0);
        bytes32[] memory last = _proof(29);
        vm.warp(UNLOCK_AT - 1);
        vm.deal(address(drop), 1 wei);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(leaves[0], first));
        vm.expectRevert(TimeLockMerkleDropH15.NotYetUnlocked.selector);
        vm.prank(alice);
        drop.claim(255, leaves[0], first);
        assertEq(drop.claimedBitMapWord(0), 0);

        vm.warp(UNLOCK_AT);
        assertTrue(drop.isWindowOpen());
        _claimAndCheckLog(alice, 255, 0, UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH15.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(255, leaves[29], last);

        // A bad attempt on the other side of a word boundary cannot reserve the next slot.
        vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
        vm.prank(alice);
        drop.claim(256, leaves[29], first);
        assertEq(drop.claimedBitMapWord(1), 0);
        _checkRecord(256, address(0), bytes32(0), 0);

        vm.warp(EXPIRES_AT - 1);
        assertTrue(drop.isWindowOpen());
        _claimAndCheckLog(bob, 256, 29, EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH15.NotYetExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(alice));
        assertEq(address(drop).balance, 1 wei);
        assertEq(alice.balance + bob.balance, 0);

        vm.warp(EXPIRES_AT);
        assertFalse(drop.isWindowOpen());
        assertTrue(drop.verifyLeaf(leaves[29], last));
        vm.expectRevert(TimeLockMerkleDropH15.DropExpired.selector);
        drop.claim(257, leaves[29], last);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(alice));
        assertEq(alice.balance, 1 wei);
        assertEq(address(drop).balance, 0);
        assertEq(drop.totalSupply(), 0);
        assertEq(drop.claimedBitMapWord(0), uint256(1) << 255);
        assertEq(drop.claimedBitMapWord(1), 1);
        _checkRecord(255, alice, leaves[0], UNLOCK_AT);
        _checkRecord(256, bob, leaves[29], EXPIRES_AT - 1);
        _checkRecord(257, address(0), bytes32(0), 0);
    }

    /// @dev Check the wire format independently of the event declaration in the implementation.
    function _claimAndCheckLog(address who, uint256 index, uint256 position, uint256 timestamp) private {
        bytes32[] memory proof = _proof(position);
        bytes32 leaf = leaves[position];
        vm.recordLogs();
        vm.prank(who, OWNER);
        drop.claim(index, leaf, proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, address(drop));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(logs[0].topics[1], bytes32(uint256(15)));
        assertEq(logs[0].topics[2], bytes32(index));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(who))));
        assertEq(logs[0].data, abi.encode(leaf, timestamp));
    }

    function _checkRecord(uint256 index, address who, bytes32 expectedLeaf, uint256 timestamp) private view {
        assertEq(drop.isClaimed(index), timestamp != 0);
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, who);
        assertEq(leaf, expectedLeaf);
        assertEq(claimedAt, timestamp);
    }

    /// @dev Exercise both ends of a full-width index. The adjacent bit shares a
    /// word, while toggling the top bit selects a distant word with the same offset.
    function testFuzz_BitmapAndRecordsPreserveBothEndsOfIndex(uint256 index, uint256 timestamp) public {
        timestamp = bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1);
        uint256 adjacent = index ^ 1;
        uint256 distant = index ^ (uint256(1) << 255);
        vm.warp(timestamp);
        _claimAndCheckLog(alice, index, 3, timestamp);
        _claimAndCheckLog(bob, adjacent, 4, timestamp);
        _claimAndCheckLog(bob, distant, 5, timestamp);

        uint256 bit = index % 256;
        assertEq(drop.claimedBitMapWord(index / 256), uint256(3) << (bit & 0xfe));
        assertEq(drop.claimedBitMapWord(distant / 256), uint256(1) << bit);
        _checkRecord(index, alice, leaves[3], timestamp);
        _checkRecord(adjacent, bob, leaves[4], timestamp);
        _checkRecord(distant, bob, leaves[5], timestamp);
        _checkRecord(distant ^ 1, address(0), bytes32(0), 0);
    }

    /// @dev Generate valid paths of varying depths using OpenZeppelin as the oracle.
    /// The production tree's leaf data is unavailable, so only the fixture root changes.
    function testFuzz_ClaimUsesTheEntireProof(bytes32 leaf, bytes32 sibling, bytes32[] memory tail) public {
        bytes32[] memory proof = new bytes32[](tail.length + 1);
        proof[0] = sibling;
        for (uint256 i; i < tail.length; ++i) {
            proof[i + 1] = tail[i];
        }
        drop = _deployWithRoot(MerkleProof.processProof(proof, leaf));
        vm.warp(UNLOCK_AT);
        assertTrue(drop.verifyLeaf(leaf, proof));
        proof[tail.length] = ~proof[tail.length];
        assertFalse(drop.verifyLeaf(leaf, proof));
        vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
        drop.claim(0, leaf, proof);
        proof[tail.length] = ~proof[tail.length];
        vm.prank(bob);
        drop.claim(0, leaf, proof);
        _checkRecord(0, bob, leaf, UNLOCK_AT);
    }
}
