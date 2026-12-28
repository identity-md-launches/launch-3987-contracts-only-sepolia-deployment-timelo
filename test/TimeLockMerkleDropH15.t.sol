// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {TimeLockMerkleDropH15} from "../src/TimeLockMerkleDropH15.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @notice Unit, fuzz and vm.warp tests of the claim path and the views.
contract TimeLockMerkleDropH15Test is DropFixture {
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        _deployFixture();
    }

    function _claimAs(address who, uint256 index, uint256 position) internal {
        bytes32[] memory proof = _proof(position);
        vm.prank(who);
        drop.claim(index, leaves[position], proof);
    }

    function _assertUnclaimed(TimeLockMerkleDropH15 target, uint256 index) internal view {
        assertFalse(target.isClaimed(index), "claimed");
        (address claimant, bytes32 leaf, uint64 claimedAt) = target.claimRecord(index);
        assertEq(claimant, address(0), "claimant");
        assertEq(leaf, bytes32(0), "leaf");
        assertEq(claimedAt, 0, "claimedAt");
    }

    function _assertClaimed(uint256 index, address who, bytes32 expectedLeaf, uint256 at) internal view {
        assertTrue(drop.isClaimed(index), "not claimed");
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, who, "claimant");
        assertEq(leaf, expectedLeaf, "leaf");
        assertEq(claimedAt, at, "claimedAt");
    }

    // ---------------------------------------------------------------------------------------------
    // Constants and metadata
    // ---------------------------------------------------------------------------------------------

    function test_Constants_AreTheBriefs() public view {
        assertEq(live.DROP_HOUR(), 15);
        assertEq(live.UNLOCK_AT(), 1_798_704_000);
        assertEq(live.EXPIRES_AT(), 1_798_790_400);
        assertEq(uint256(live.EXPIRES_AT()) - uint256(live.UNLOCK_AT()), 86_400, "window is exactly 24 hours");
        assertEq(live.MERKLE_ROOT(), 0x2480f0db2c27316ba2779093adaf1c2b8e693f75b4a95f2af80003274d6525a2);
        assertEq(live.OWNER(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        assertEq(live.owner(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
    }

    function test_Metadata_SymbolNameAndZeroSupply() public view {
        assertEq(live.symbol(), "TLMD15");
        assertEq(live.name(), "TimeLockMerkleDropH15");
        assertEq(live.totalSupply(), 0);
    }

    function test_PatchedFixture_DiffersFromProductionOnlyInTheRoot() public view {
        bytes memory a = address(live).code;
        bytes memory b = address(drop).code;
        assertEq(a.length, b.length, "length");
        uint256 differingBytes;
        for (uint256 i; i < a.length; ++i) {
            if (a[i] != b[i]) ++differingBytes;
        }
        assertGt(differingBytes, 0);
        // One or more copies of a 32-byte constant: nothing else may differ.
        assertLe(differingBytes, 32 * 4);
        assertEq(drop.MERKLE_ROOT(), testRoot);
        assertEq(drop.UNLOCK_AT(), UNLOCK_AT);
        assertEq(drop.EXPIRES_AT(), EXPIRES_AT);
        assertEq(drop.owner(), OWNER);
    }

    // ---------------------------------------------------------------------------------------------
    // Window view
    // ---------------------------------------------------------------------------------------------

    function test_IsWindowOpen_Boundaries() public {
        vm.warp(UNLOCK_AT - 1);
        assertFalse(live.isWindowOpen(), "UNLOCK_AT - 1");
        vm.warp(UNLOCK_AT);
        assertTrue(live.isWindowOpen(), "UNLOCK_AT");
        vm.warp(EXPIRES_AT - 1);
        assertTrue(live.isWindowOpen(), "EXPIRES_AT - 1");
        vm.warp(EXPIRES_AT);
        assertFalse(live.isWindowOpen(), "EXPIRES_AT");
    }

    function testFuzz_IsWindowOpen_MatchesDefinition(uint64 timestamp) public {
        vm.warp(timestamp);
        assertEq(live.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);
    }

    // ---------------------------------------------------------------------------------------------
    // Claim: time lock (vm.warp)
    // ---------------------------------------------------------------------------------------------

    function test_Claim_RevertsOneSecondBeforeUnlock() public {
        bytes32[] memory proof = _proof(3);
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH15.NotYetUnlocked.selector);
        vm.prank(alice);
        drop.claim(3, leaves[3], proof);
        _assertUnclaimed(drop, 3);
    }

    function test_Claim_SucceedsExactlyAtUnlock() public {
        bytes32[] memory proof = _proof(3);
        vm.warp(UNLOCK_AT);

        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH15.DropClaimed(DROP_HOUR, 3, alice, leaves[3], uint64(UNLOCK_AT));
        vm.prank(alice);
        drop.claim(3, leaves[3], proof);

        _assertClaimed(3, alice, leaves[3], UNLOCK_AT);
    }

    function test_Claim_SucceedsOneSecondBeforeExpiry() public {
        bytes32[] memory proof = _proof(29);
        vm.warp(EXPIRES_AT - 1);

        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH15.DropClaimed(DROP_HOUR, 29, bob, leaves[29], uint64(EXPIRES_AT - 1));
        vm.prank(bob);
        drop.claim(29, leaves[29], proof);

        _assertClaimed(29, bob, leaves[29], EXPIRES_AT - 1);
    }

    function test_Claim_RevertsExactlyAtExpiry() public {
        bytes32[] memory proof = _proof(3);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH15.DropExpired.selector);
        vm.prank(alice);
        drop.claim(3, leaves[3], proof);
        _assertUnclaimed(drop, 3);
    }

    function test_Claim_StaysExpiredForever() public {
        bytes32[] memory proof = _proof(3);
        vm.warp(EXPIRES_AT + 365 days);
        vm.expectRevert(TimeLockMerkleDropH15.DropExpired.selector);
        drop.claim(3, leaves[3], proof);
        vm.warp(type(uint64).max);
        vm.expectRevert(TimeLockMerkleDropH15.DropExpired.selector);
        drop.claim(3, leaves[3], proof);
    }

    function test_Claim_LiveContractIsLockedBeforeUnlockEvenAtDeployTime() public {
        // The constructor ran at the test's default timestamp, long before UNLOCK_AT.
        assertLt(block.timestamp, UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH15.NotYetUnlocked.selector);
        live.claim(0, bytes32(uint256(1)), new bytes32[](1));
    }

    function testFuzz_Claim_RevertsBeforeUnlock(uint256 timestamp, uint256 index, uint256 position) public {
        timestamp = bound(timestamp, 0, UNLOCK_AT - 1);
        position = bound(position, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = _proof(position);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH15.NotYetUnlocked.selector);
        drop.claim(index, leaves[position], proof);
        assertFalse(drop.isClaimed(index));
    }

    function testFuzz_Claim_RevertsFromExpiryOn(uint256 timestamp, uint256 index, uint256 position) public {
        timestamp = bound(timestamp, EXPIRES_AT, type(uint64).max);
        position = bound(position, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = _proof(position);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH15.DropExpired.selector);
        drop.claim(index, leaves[position], proof);
        assertFalse(drop.isClaimed(index));
    }

    function testFuzz_Claim_SucceedsAnywhereInWindow(uint256 timestamp, uint256 index, uint256 position, address who)
        public
    {
        timestamp = bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1);
        position = bound(position, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = _proof(position);
        vm.warp(timestamp);

        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH15.DropClaimed(DROP_HOUR, index, who, leaves[position], uint64(timestamp));
        vm.prank(who);
        drop.claim(index, leaves[position], proof);

        _assertClaimed(index, who, leaves[position], timestamp);
        // Exactly one bit of exactly one word was set.
        assertEq(drop.claimedBitMapWord(index >> 8), uint256(1) << (index & 0xff));
        unchecked {
            assertFalse(drop.isClaimed(index + 1));
            assertFalse(drop.isClaimed(index - 1));
            assertFalse(drop.isClaimed(index + 256));
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Claim: duplicates and the packed bitmap
    // ---------------------------------------------------------------------------------------------

    function test_Claim_RevertsOnDuplicate() public {
        vm.warp(UNLOCK_AT);
        _claimAs(alice, 7, 7);

        bytes32[] memory proof = _proof(7);
        // Same account, same leaf.
        vm.expectRevert(TimeLockMerkleDropH15.AlreadyClaimed.selector);
        vm.prank(alice);
        drop.claim(7, leaves[7], proof);

        // Another account, later in the window.
        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH15.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(7, leaves[7], proof);

        // Another valid leaf cannot overwrite the index either.
        bytes32[] memory otherProof = _proof(8);
        vm.expectRevert(TimeLockMerkleDropH15.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(7, leaves[8], otherProof);

        // The first record is intact.
        _assertClaimed(7, alice, leaves[7], UNLOCK_AT);
    }

    function testFuzz_Claim_DuplicateAlwaysReverts(uint256 index, uint256 first, uint256 second, address who) public {
        first = bound(first, 0, LEAF_COUNT - 1);
        second = bound(second, 0, LEAF_COUNT - 1);
        vm.warp(UNLOCK_AT + 1 hours);
        _claimAs(alice, index, first);

        bytes32[] memory proof = _proof(second);
        vm.warp(UNLOCK_AT + 2 hours);
        vm.expectRevert(TimeLockMerkleDropH15.AlreadyClaimed.selector);
        vm.prank(who);
        drop.claim(index, leaves[second], proof);

        _assertClaimed(index, alice, leaves[first], UNLOCK_AT + 1 hours);
    }

    function test_Claim_BitmapPacksIndicesIntoWords() public {
        vm.warp(UNLOCK_AT);
        _claimAs(alice, 0, 0);
        _claimAs(alice, 1, 1);
        _claimAs(bob, 255, 2);
        assertEq(drop.claimedBitMapWord(0), (uint256(1) << 255) | 3, "word 0");
        assertEq(drop.claimedBitMapWord(1), 0, "word 1 untouched");

        _claimAs(bob, 256, 3);
        _claimAs(bob, 258, 4);
        assertEq(drop.claimedBitMapWord(1), 5, "word 1");
        assertEq(drop.claimedBitMapWord(0), (uint256(1) << 255) | 3, "word 0 unchanged");

        _claimAs(alice, type(uint256).max, 5);
        assertEq(drop.claimedBitMapWord(type(uint256).max >> 8), uint256(1) << 255, "last word");

        assertTrue(drop.isClaimed(0) && drop.isClaimed(1) && drop.isClaimed(255));
        assertTrue(drop.isClaimed(256) && drop.isClaimed(258) && drop.isClaimed(type(uint256).max));
        _assertUnclaimed(drop, 2);
        _assertUnclaimed(drop, 254);
        _assertUnclaimed(drop, 257);
        _assertUnclaimed(drop, type(uint256).max - 1);
    }

    function test_Claim_EveryFixtureLeafIsClaimable() public {
        vm.warp(UNLOCK_AT);
        for (uint256 i; i < LEAF_COUNT; ++i) {
            bytes32[] memory proof = _proof(i);
            assertTrue(drop.verifyLeaf(leaves[i], proof), "verifyLeaf");
            assertTrue(MerkleProof.verify(proof, testRoot, leaves[i]), "OpenZeppelin agrees");
            vm.warp(UNLOCK_AT + i * 60);
            _claimAs(i % 2 == 0 ? alice : bob, i, i);
            _assertClaimed(i, i % 2 == 0 ? alice : bob, leaves[i], UNLOCK_AT + i * 60);
        }
        assertEq(drop.claimedBitMapWord(0), (uint256(1) << LEAF_COUNT) - 1);
    }

    // ---------------------------------------------------------------------------------------------
    // Claim: proofs
    // ---------------------------------------------------------------------------------------------

    function test_Claim_RevertsOnInvalidProof() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(5);

        // A leaf that is not in the tree.
        vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
        drop.claim(5, keccak256("not a leaf"), proof);

        // A real leaf with another leaf's proof.
        vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
        drop.claim(5, leaves[9], proof);

        // A real leaf with one proof element flipped.
        bytes32[] memory tampered = _proof(5);
        tampered[tampered.length - 1] ^= bytes32(uint256(1));
        vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
        drop.claim(5, leaves[5], tampered);

        // A real leaf with a truncated proof.
        bytes32[] memory truncated = new bytes32[](proof.length - 1);
        for (uint256 i; i < truncated.length; ++i) {
            truncated[i] = proof[i];
        }
        vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
        drop.claim(5, leaves[5], truncated);

        // A real leaf with no proof at all.
        vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
        drop.claim(5, leaves[5], new bytes32[](0));

        _assertUnclaimed(drop, 5);

        // The untampered proof still works afterwards.
        drop.claim(5, leaves[5], proof);
        assertTrue(drop.isClaimed(5));
    }

    function test_Claim_RootItselfWithEmptyProofIsRejected() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory none = new bytes32[](0);

        // OpenZeppelin alone would accept the public root as its own "leaf".
        assertTrue(MerkleProof.verify(none, LIVE_ROOT, LIVE_ROOT));

        assertFalse(live.verifyLeaf(LIVE_ROOT, none));
        vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
        live.claim(0, LIVE_ROOT, none);
        _assertUnclaimed(live, 0);

        assertFalse(drop.verifyLeaf(testRoot, none));
        vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
        drop.claim(0, testRoot, none);
        _assertUnclaimed(drop, 0);
    }

    function test_Claim_FixtureProofsDoNotWorkAgainstProductionRoot() public {
        vm.warp(UNLOCK_AT);
        for (uint256 i; i < LEAF_COUNT; ++i) {
            bytes32[] memory proof = _proof(i);
            assertFalse(live.verifyLeaf(leaves[i], proof));
            vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
            live.claim(i, leaves[i], proof);
        }
    }

    function testFuzz_Claim_ArbitraryProofFailsAgainstProductionRoot(
        uint256 timestamp,
        uint256 index,
        bytes32 leaf,
        bytes32[] memory proof
    ) public {
        timestamp = bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1);
        vm.warp(timestamp);
        assertFalse(live.verifyLeaf(leaf, proof));
        vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
        live.claim(index, leaf, proof);
        assertFalse(live.isClaimed(index));
    }

    function testFuzz_Claim_TamperedProofReverts(uint256 position, uint256 element, uint256 bit, uint256 index) public {
        position = bound(position, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = _proof(position);
        element = bound(element, 0, proof.length - 1);
        proof[element] ^= bytes32(uint256(1) << bound(bit, 0, 255));

        vm.warp(UNLOCK_AT);
        assertFalse(drop.verifyLeaf(leaves[position], proof));
        vm.expectRevert(TimeLockMerkleDropH15.InvalidProof.selector);
        drop.claim(index, leaves[position], proof);
    }

    function testFuzz_VerifyLeaf_IsOpenZeppelinVerifyMinusEmptyProofs(bytes32 leaf, bytes32[] memory proof)
        public
        view
    {
        bool expected = proof.length != 0 && MerkleProof.verify(proof, testRoot, leaf);
        assertEq(drop.verifyLeaf(leaf, proof), expected);
    }

    function testFuzz_VerifyLeaf_IgnoresTheClock(uint64 timestamp, uint256 position) public {
        position = bound(position, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = _proof(position);
        vm.warp(timestamp);
        assertTrue(drop.verifyLeaf(leaves[position], proof));
        assertFalse(drop.verifyLeaf(~leaves[position], proof));
    }

    // ---------------------------------------------------------------------------------------------
    // Claim: order of the checks
    // ---------------------------------------------------------------------------------------------

    function test_Claim_CheckOrder() public {
        bytes32[] memory proof = _proof(1);
        bytes32[] memory bad = new bytes32[](1);

        // Time lock is reported before a bad proof.
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH15.NotYetUnlocked.selector);
        drop.claim(1, bytes32(0), bad);

        // AlreadyClaimed is reported before a bad proof.
        vm.warp(UNLOCK_AT);
        drop.claim(1, leaves[1], proof);
        vm.expectRevert(TimeLockMerkleDropH15.AlreadyClaimed.selector);
        drop.claim(1, bytes32(0), bad);

        // Expiry is reported before AlreadyClaimed and before a bad proof.
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH15.DropExpired.selector);
        drop.claim(1, leaves[1], proof);
        vm.expectRevert(TimeLockMerkleDropH15.DropExpired.selector);
        drop.claim(2, bytes32(0), bad);
    }

    function test_Claim_RecordsSurviveExpiry() public {
        vm.warp(UNLOCK_AT + 123);
        _claimAs(alice, 11, 11);
        vm.warp(EXPIRES_AT + 30 days);
        _assertClaimed(11, alice, leaves[11], UNLOCK_AT + 123);
        _assertUnclaimed(drop, 12);
    }

    function test_Claim_IsNotPayableAndMovesNoEth() public {
        vm.warp(UNLOCK_AT);
        vm.deal(address(drop), 1 ether);
        vm.deal(alice, 1 ether);
        bytes32[] memory proof = _proof(0);

        vm.prank(alice);
        (bool ok,) = address(drop).call{value: 1}(abi.encodeCall(drop.claim, (0, leaves[0], proof)));
        assertFalse(ok, "claim must not accept ETH");

        vm.prank(alice);
        drop.claim(0, leaves[0], proof);
        assertEq(address(drop).balance, 1 ether, "claims pay nothing out");
        assertEq(alice.balance, 1 ether);
    }

    // ---------------------------------------------------------------------------------------------
    // Documented limits of the requested design (see README, "Assumptions")
    // ---------------------------------------------------------------------------------------------

    /// @dev The contract receives the leaf already hashed, so it cannot tie a leaf to an index or to an
    /// account: one proof can be presented for several indices, by different callers.
    function test_Documented_LeafIsNotBoundToIndexOrCaller() public {
        vm.warp(UNLOCK_AT);
        _claimAs(alice, 100, 4);
        _claimAs(bob, 101, 4);
        _assertClaimed(100, alice, leaves[4], UNLOCK_AT);
        _assertClaimed(101, bob, leaves[4], UNLOCK_AT);
    }

    /// @dev Any inner node of the tree proves against the root with a shorter proof. Consumers of
    /// `DropClaimed` must check the `leaf` field against the published leaf set.
    function test_Documented_InnerNodeProvesLikeALeaf() public view {
        bytes32[] memory proof = _proof(0);
        bytes32 inner = MerkleTreeLib.hashPair(leaves[0], proof[0]);
        bytes32[] memory shorter = new bytes32[](proof.length - 1);
        for (uint256 i; i < shorter.length; ++i) {
            shorter[i] = proof[i + 1];
        }
        assertTrue(drop.verifyLeaf(inner, shorter));
    }
}
