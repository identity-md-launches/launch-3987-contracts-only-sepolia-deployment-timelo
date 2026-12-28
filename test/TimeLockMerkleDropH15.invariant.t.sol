// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH15} from "../src/TimeLockMerkleDropH15.sol";
import {DropFixture} from "./utils/DropFixture.sol";

/// @dev Drives the vault with random claims, deposits, sweeps and clock jumps, and keeps its own books.
contract DropHandler is Test {
    uint256 internal constant UNLOCK_AT = 1_798_704_000;
    uint256 internal constant EXPIRES_AT = 1_798_790_400;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 public constant INDEX_SLOTS = 24;

    TimeLockMerkleDropH15 internal immutable VAULT;
    bytes32[] internal leaves;
    bytes32[][] internal proofs;
    address payable internal immutable TREASURY;

    // Ghost state.
    uint256 public deposited;
    uint256 public swept;
    uint256 public violations;
    uint256 public claims;
    uint256 public sweeps;
    mapping(uint256 index => bool) public ghostClaimed;
    mapping(uint256 index => address) public ghostClaimant;
    mapping(uint256 index => bytes32) public ghostLeaf;
    mapping(uint256 index => uint256) public ghostClaimedAt;

    constructor(TimeLockMerkleDropH15 vault, bytes32[] memory leaves_, bytes32[][] memory proofs_) {
        VAULT = vault;
        TREASURY = payable(makeAddr("handler treasury"));
        for (uint256 i; i < leaves_.length; ++i) {
            leaves.push(leaves_[i]);
            proofs.push(proofs_[i]);
        }
    }

    /// @dev Spreads the candidate indices over several bitmap words, including bit 255 / bit 0 neighbours.
    function indexAt(uint256 slot) public pure returns (uint256) {
        return slot * 51;
    }

    function claim(uint256 slotSeed, uint256 leafSeed, uint256 actorSeed, bool corrupt) external {
        uint256 index = indexAt(bound(slotSeed, 0, INDEX_SLOTS - 1));
        uint256 position = bound(leafSeed, 0, leaves.length - 1);
        address actor = address(uint160(bound(actorSeed, 0x1000, 0x1010)));
        bytes32 leaf = corrupt ? ~leaves[position] : leaves[position];
        bytes32[] memory proof = proofs[position];
        bool windowOpen = block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;

        vm.prank(actor);
        try VAULT.claim(index, leaf, proof) {
            if (!windowOpen || corrupt || ghostClaimed[index]) ++violations;
            ghostClaimed[index] = true;
            ghostClaimant[index] = actor;
            ghostLeaf[index] = leaf;
            ghostClaimedAt[index] = block.timestamp;
            ++claims;
        } catch {
            // A well-formed claim on a free index inside the window must not fail.
            if (windowOpen && !corrupt && !ghostClaimed[index]) ++violations;
        }
    }

    function deposit(uint256 amount) external {
        amount = bound(amount, 0, 10 ether);
        vm.deal(address(this), amount);
        (bool ok,) = address(VAULT).call{value: amount}("");
        if (ok) deposited += amount;
        else ++violations;
    }

    function sweep(bool asOwner) external {
        uint256 balance = address(VAULT).balance;
        bool allowed = asOwner && block.timestamp >= EXPIRES_AT;
        vm.prank(asOwner ? OWNER : address(0xBEEF));
        try VAULT.sweepAfterExpiry(TREASURY) {
            if (!allowed) ++violations;
            swept += balance;
            ++sweeps;
        } catch {
            if (allowed) ++violations;
        }
    }

    function jump(uint256 secondsForward) external {
        vm.warp(block.timestamp + bound(secondsForward, 0, 12 hours));
    }

    function treasuryBalance() external view returns (uint256) {
        return TREASURY.balance;
    }
}

/// @notice Stateful invariants over random sequences that start before unlock and run past expiry.
contract TimeLockMerkleDropH15InvariantTest is DropFixture {
    DropHandler internal handler;

    function setUp() public {
        _deployFixture();
        bytes32[][] memory proofs = new bytes32[][](LEAF_COUNT);
        for (uint256 i; i < LEAF_COUNT; ++i) {
            proofs[i] = _proof(i);
        }
        handler = new DropHandler(drop, leaves, proofs);
        // Start half a day before unlock so one run crosses unlock, the window and expiry.
        vm.warp(UNLOCK_AT - 12 hours);
        targetContract(address(handler));
    }

    /// @dev A fixed walk through the handler, so the invariants above are known not to hold vacuously:
    /// its claims and sweeps do succeed when the rules allow them, and only then.
    function test_Handler_ReachesEveryPhase() public {
        handler.deposit(1 ether);
        handler.claim(0, 0, 0, false); // before unlock: refused
        handler.sweep(true); // before unlock: refused
        assertEq(handler.claims(), 0);

        handler.jump(12 hours); // UNLOCK_AT
        assertEq(block.timestamp, UNLOCK_AT);
        handler.claim(0, 0, 0, false);
        handler.claim(0, 1, 1, false); // duplicate index: refused
        handler.claim(1, 1, 1, true); // corrupted leaf: refused
        handler.claim(5, 2, 2, false);
        handler.sweep(true); // window open: refused
        handler.sweep(false);
        assertEq(handler.claims(), 2);
        assertEq(handler.sweeps(), 0);

        handler.jump(12 hours);
        handler.jump(12 hours); // EXPIRES_AT
        assertEq(block.timestamp, EXPIRES_AT);
        handler.claim(2, 3, 3, false); // expired: refused
        handler.sweep(false); // stranger: refused
        handler.sweep(true);
        assertEq(handler.claims(), 2);
        assertEq(handler.sweeps(), 1);
        assertEq(handler.swept(), 1 ether);

        invariant_GatingIsNeverViolated();
        invariant_EthIsConserved();
        invariant_RecordsMatchClaims();
        invariant_ConstantsHold();
    }

    /// @dev Every call behaved as the gating rules say: no claim outside the window, with a bad proof or
    /// twice; no sweep before expiry or by a stranger; nothing valid was refused.
    function invariant_GatingIsNeverViolated() public view {
        assertEq(handler.violations(), 0);
    }

    /// @dev ETH only leaves through sweeps: balance == deposits - sweeps, and all swept ETH reached the
    /// recipient the owner named.
    function invariant_EthIsConserved() public view {
        assertEq(address(drop).balance, handler.deposited() - handler.swept());
        assertEq(handler.treasuryBalance(), handler.swept());
        if (block.timestamp < EXPIRES_AT) assertEq(handler.swept(), 0);
    }

    /// @dev The bitmap and the records always agree with each other and with what was actually claimed.
    function invariant_RecordsMatchClaims() public view {
        uint256 slots = handler.INDEX_SLOTS();
        for (uint256 slot; slot < slots; ++slot) {
            uint256 index = handler.indexAt(slot);
            bool claimed = drop.isClaimed(index);
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
            assertEq(claimed, handler.ghostClaimed(index));
            assertEq(claimant, handler.ghostClaimant(index));
            assertEq(leaf, handler.ghostLeaf(index));
            assertEq(claimedAt, handler.ghostClaimedAt(index));
            assertEq(claimed, claimant != address(0));
            assertEq(drop.claimedBitMapWord(index >> 8) >> (index & 0xff) & 1 == 1, claimed);
            if (claimed) {
                assertGe(claimedAt, UNLOCK_AT);
                assertLt(claimedAt, EXPIRES_AT);
            }
        }
    }

    /// @dev Not a token, and the constants cannot move.
    function invariant_ConstantsHold() public view {
        assertEq(drop.totalSupply(), 0);
        assertEq(drop.owner(), OWNER);
        assertEq(drop.UNLOCK_AT(), UNLOCK_AT);
        assertEq(drop.EXPIRES_AT(), EXPIRES_AT);
        assertEq(drop.MERKLE_ROOT(), testRoot);
    }
}
