// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title TimeLockMerkleDropH15 (TLMD15)
/// @notice Hour 15 of 24 of the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
/// "Hour 15 - Thirty Binary Slots for Twenty-Six Morse Letters".
///
/// A non-token, time-locked Merkle claim vault. A claim moves no value: it records, once per index, who
/// presented a leaf that proves against `MERKLE_ROOT`, and when. Claims are accepted only while
/// `UNLOCK_AT <= block.timestamp < EXPIRES_AT`.
///
/// @dev Every parameter is a compile-time constant; the constructor takes no arguments, reads no chain state
/// and therefore cannot revert on `block.timestamp`. There is no pause, no proxy, no upgrade path, no token,
/// no fee and no admin power other than `sweepAfterExpiry`, which lets `OWNER` withdraw native ETH that was
/// optionally sent here, and only once the drop has expired.
contract TimeLockMerkleDropH15 is ReentrancyGuard {
    // ---------------------------------------------------------------------------------------------
    // Constants
    // ---------------------------------------------------------------------------------------------

    /// @notice Which hourly drop of the series this vault is.
    uint8 public constant DROP_HOUR = 15;

    /// @notice First second at which claims are accepted: 2026-12-31T08:00:00Z.
    uint64 public constant UNLOCK_AT = 1_798_704_000;

    /// @notice First second at which claims are refused again: 2027-01-01T08:00:00Z (`UNLOCK_AT` + 86400).
    uint64 public constant EXPIRES_AT = 1_798_790_400;

    /// @notice Root of the Merkle tree of claimable leaves (OpenZeppelin sorted-pair keccak256 tree).
    bytes32 public constant MERKLE_ROOT = 0x2480f0db2c27316ba2779093adaf1c2b8e693f75b4a95f2af80003274d6525a2;

    /// @notice The only account allowed to call `sweepAfterExpiry`. Fixed for the life of the contract.
    address public constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    // ---------------------------------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------------------------------

    struct ClaimRecord {
        address claimant; // 20 bytes, packed with `claimedAt` in one slot
        uint64 claimedAt; //  8 bytes
        bytes32 leaf;
    }

    /// @dev Packed claim bitmap: bit `index % 256` of word `index / 256` is set once `index` is claimed.
    mapping(uint256 wordIndex => uint256 word) private _claimedBitMap;

    /// @dev Who claimed each index, with which leaf, and when.
    mapping(uint256 index => ClaimRecord record) private _claimRecords;

    // ---------------------------------------------------------------------------------------------
    // Events and errors
    // ---------------------------------------------------------------------------------------------

    /// @notice Emitted once for every successful claim.
    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    /// @notice Emitted when native ETH is sent to the vault.
    event EthReceived(address indexed from, uint256 amount);

    /// @notice Emitted when the owner sweeps the vault's native ETH after expiry.
    event EthSwept(address indexed to, uint256 amount);

    /// @notice `claim` was called before `UNLOCK_AT`.
    error NotYetUnlocked();
    /// @notice `claim` was called at or after `EXPIRES_AT`.
    error DropExpired();
    /// @notice The index was already claimed.
    error AlreadyClaimed();
    /// @notice The leaf does not prove against `MERKLE_ROOT` with the given proof.
    error InvalidProof();
    /// @notice The caller is not `OWNER`.
    error NotOwner();
    /// @notice `sweepAfterExpiry` was called before `EXPIRES_AT`.
    error NotYetExpired();
    /// @notice The sweep recipient is the zero address.
    error ZeroAddress();
    /// @notice The sweep recipient refused the ETH.
    error SweepFailed();

    // ---------------------------------------------------------------------------------------------
    // Receiving ETH (optional)
    // ---------------------------------------------------------------------------------------------

    /// @notice Accepts optional native ETH. Claims never pay it out; only `sweepAfterExpiry` moves it.
    receive() external payable {
        emit EthReceived(msg.sender, msg.value);
    }

    // ---------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------

    /// @notice Human-readable name of this vault.
    function name() external pure returns (string memory) {
        return "TimeLockMerkleDropH15";
    }

    /// @notice Short identifier of this vault. It is not a token.
    function symbol() external pure returns (string memory) {
        return "TLMD15";
    }

    /// @notice Always zero: this vault mints and holds no token.
    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    /// @notice The account allowed to sweep after expiry (same as `OWNER`).
    function owner() external pure returns (address) {
        return OWNER;
    }

    /// @notice True while claims are accepted: `UNLOCK_AT <= block.timestamp < EXPIRES_AT`.
    function isWindowOpen() public view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    /// @notice Whether `index` has been claimed.
    function isClaimed(uint256 index) public view returns (bool) {
        return _claimedBitMap[index >> 8] & (uint256(1) << (index & 0xff)) != 0;
    }

    /// @notice One 256-bit word of the claim bitmap: bit `i` is the claimed flag of index `wordIndex * 256 + i`.
    function claimedBitMapWord(uint256 wordIndex) external view returns (uint256) {
        return _claimedBitMap[wordIndex];
    }

    /// @notice The stored claim for `index`; all zero while the index is unclaimed.
    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _claimRecords[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Whether `claim` would accept `leaf` with `proof`, ignoring the time window and the index.
    /// @dev `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`, except that an empty proof is never accepted:
    /// with an empty proof OpenZeppelin's check degenerates to `leaf == MERKLE_ROOT`, and the root is public,
    /// so accepting it would let anyone claim without knowing a single leaf of the tree.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) public pure returns (bool) {
        return proof.length != 0 && MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }

    // ---------------------------------------------------------------------------------------------
    // Claiming
    // ---------------------------------------------------------------------------------------------

    /// @notice Records the caller as the claimant of `index`, given a `leaf` that proves against `MERKLE_ROOT`.
    /// @dev Checks run in this order: `NotYetUnlocked`, `DropExpired`, `AlreadyClaimed`, `InvalidProof`.
    /// No external call is made and no value moves.
    /// @param index Slot to claim; each index can be claimed exactly once.
    /// @param leaf Leaf hash of the Merkle tree.
    /// @param proof Sibling hashes from the leaf up to the root (sorted-pair keccak256).
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();

        uint256 wordIndex = index >> 8;
        uint256 mask = uint256(1) << (index & 0xff);
        uint256 word = _claimedBitMap[wordIndex];
        if (word & mask != 0) revert AlreadyClaimed();

        if (!verifyLeaf(leaf, proof)) revert InvalidProof();

        // The window check above bounds block.timestamp below EXPIRES_AT, so the cast cannot truncate.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 claimedAt = uint64(block.timestamp);
        _claimedBitMap[wordIndex] = word | mask;
        _claimRecords[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});

        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    // ---------------------------------------------------------------------------------------------
    // Post-expiry sweep (the only privileged function)
    // ---------------------------------------------------------------------------------------------

    /// @notice Sends the vault's whole native ETH balance to `to`. Owner only, and only once
    /// `block.timestamp >= EXPIRES_AT`.
    /// @dev A zero balance is swept as a zero-value transfer rather than a revert. A recipient that refuses
    /// the ETH makes the call revert, leaving the balance in place for another attempt.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert NotYetExpired();
        if (to == address(0)) revert ZeroAddress();

        uint256 amount = address(this).balance;
        emit EthSwept(to, amount);

        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert SweepFailed();
    }
}
