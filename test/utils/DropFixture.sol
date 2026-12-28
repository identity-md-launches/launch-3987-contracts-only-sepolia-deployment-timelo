// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH15} from "../../src/TimeLockMerkleDropH15.sol";
import {MerkleTreeLib} from "./MerkleTreeLib.sol";

/// @notice Shared set-up for the TimeLockMerkleDropH15 suites.
///
/// The production Merkle root is a constant whose leaves only the requester knows, so no test can build a
/// valid proof against it. The suites therefore use two instances:
///
/// - `live`: the contract exactly as it is deployed. Everything that needs no valid proof runs on it.
/// - `drop`: the same runtime bytecode with only the 32-byte root constant replaced by the root of a
///   30-leaf tree built here (`vm.etch`). Every other byte, and so every other behaviour, is production's.
///
/// The expected constants below are written out again on purpose, instead of being read from the contract,
/// so a wrong constant in the source fails the suite.
abstract contract DropFixture is Test {
    uint8 internal constant DROP_HOUR = 15;
    uint256 internal constant UNLOCK_AT = 1_798_704_000; // 2026-12-31T08:00:00Z
    uint256 internal constant EXPIRES_AT = 1_798_790_400; // 2027-01-01T08:00:00Z
    bytes32 internal constant LIVE_ROOT = 0x2480f0db2c27316ba2779093adaf1c2b8e693f75b4a95f2af80003274d6525a2;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    uint256 internal constant LEAF_COUNT = 30;

    TimeLockMerkleDropH15 internal live;
    TimeLockMerkleDropH15 internal drop;
    bytes32[] internal leaves;
    bytes32 internal testRoot;

    function _deployFixture() internal {
        live = new TimeLockMerkleDropH15();
        for (uint256 i; i < LEAF_COUNT; ++i) {
            leaves.push(_leafAt(i));
        }
        testRoot = MerkleTreeLib.root(leaves);
        drop = _deployWithRoot(testRoot);
    }

    /// @dev The fixture's own leaf format. The production tree's leaf format is the requester's.
    function _leafAt(uint256 position) internal pure returns (bytes32) {
        return keccak256(abi.encode("TLMD15 fixture leaf", position));
    }

    function _proof(uint256 position) internal view returns (bytes32[] memory) {
        return MerkleTreeLib.proof(leaves, position);
    }

    /// @dev Deploys the real contract, then swaps every occurrence of the production root in its runtime
    /// code for `newRoot`. Storage written by the constructor (the reentrancy guard) stays as deployed.
    function _deployWithRoot(bytes32 newRoot) internal returns (TimeLockMerkleDropH15 patched) {
        patched = new TimeLockMerkleDropH15();
        bytes memory code = address(patched).code;
        uint256 replaced;
        for (uint256 i; i + 32 <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word == LIVE_ROOT) {
                assembly ("memory-safe") {
                    mstore(add(add(code, 32), i), newRoot)
                }
                ++replaced;
                i += 31;
            }
        }
        assertGt(replaced, 0, "production root not found in runtime code");
        vm.etch(address(patched), code);
        assertEq(patched.MERKLE_ROOT(), newRoot, "root not replaced");
    }
}
