// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "../script/Deploy.s.sol";
import {TimeLockMerkleDropH15} from "../src/TimeLockMerkleDropH15.sol";

/// @dev Deploys init code with CREATE2 and no value, the way a launch factory does.
contract Create2Factory {
    function deploy(bytes memory initCode, bytes32 salt) external returns (address created) {
        assembly ("memory-safe") {
            created := create2(0, add(initCode, 32), mload(initCode), salt)
        }
        require(created != address(0) && created.code.length != 0, "constructor failed");
    }
}

/// @notice Deployment properties: no constructor arguments, no dependence on the clock, the chain or the
/// deployer, bounded runtime without DELEGATECALL / CALLCODE / SELFDESTRUCT, and an owner that is neither
/// the factory nor the transaction's sender.
contract LaunchRehearsalTest is Test {
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    Create2Factory internal factory;

    function setUp() public {
        factory = new Create2Factory();
    }

    function _deployThroughFactory(bytes32 salt) internal returns (TimeLockMerkleDropH15) {
        return TimeLockMerkleDropH15(payable(factory.deploy(type(TimeLockMerkleDropH15).creationCode, salt)));
    }

    function _assertFreshVault(TimeLockMerkleDropH15 vault) internal view {
        assertEq(vault.symbol(), "TLMD15");
        assertEq(vault.totalSupply(), 0);
        assertEq(vault.DROP_HOUR(), 15);
        assertEq(vault.UNLOCK_AT(), 1_798_704_000);
        assertEq(vault.EXPIRES_AT(), 1_798_790_400);
        assertEq(vault.MERKLE_ROOT(), 0x2480f0db2c27316ba2779093adaf1c2b8e693f75b4a95f2af80003274d6525a2);
        assertEq(vault.owner(), OWNER);
        assertEq(address(vault).balance, 0);
        assertFalse(vault.isClaimed(0));
        assertEq(vault.claimedBitMapWord(0), 0);
    }

    function test_Constructor_TakesNoArguments() public pure {
        // The creation code is the whole init code: nothing is appended to it.
        assertGt(type(TimeLockMerkleDropH15).creationCode.length, type(TimeLockMerkleDropH15).runtimeCode.length);
    }

    function test_Deploy_OnSepoliaThroughAFactory() public {
        vm.chainId(11_155_111);
        TimeLockMerkleDropH15 vault = _deployThroughFactory(keccak256("TLMD15"));
        _assertFreshVault(vault);
        // Ownership is baked in: not the factory, not this caller, not the transaction's origin.
        assertTrue(vault.owner() != address(factory));
        assertTrue(vault.owner() != address(this));
        assertTrue(vault.owner() != tx.origin);
    }

    function test_Deploy_NeverRevertsOnTheClock() public {
        uint256[7] memory timestamps =
            [uint256(0), 1, 1_798_704_000 - 1, 1_798_704_000, 1_798_790_400 - 1, 1_798_790_400, type(uint64).max];
        for (uint256 i; i < timestamps.length; ++i) {
            vm.warp(timestamps[i]);
            _assertFreshVault(_deployThroughFactory(bytes32(i)));
        }
    }

    function testFuzz_Deploy_AtAnyTimeOnAnyChainByAnyone(
        uint64 timestamp,
        uint64 chainId,
        address deployer,
        bytes32 salt
    ) public {
        vm.warp(timestamp);
        vm.chainId(chainId);

        vm.prank(deployer);
        _assertFreshVault(_deployThroughFactory(salt));

        vm.prank(deployer);
        _assertFreshVault(new TimeLockMerkleDropH15());
    }

    function test_Deploy_ScriptFunctionDeploysTheSameContract() public {
        Deploy script = new Deploy();
        TimeLockMerkleDropH15 vault = script.deploy();
        _assertFreshVault(vault);
        assertEq(address(vault).code, type(TimeLockMerkleDropH15).runtimeCode);
    }

    /// @dev Walks the reachable runtime code the way the launch's protected check does.
    function test_Runtime_IsBoundedAndHasNoEscapeOpcodes() public {
        bytes memory code = address(_deployThroughFactory(bytes32(0))).code;
        assertGt(code.length, 0, "missing runtime");
        assertLe(code.length, 24_576, "runtime exceeds EIP-170");
        assertLe(type(TimeLockMerkleDropH15).creationCode.length, 49_152, "init code exceeds EIP-3860");

        bool reachable = true;
        for (uint256 j; j < code.length; ++j) {
            uint8 op = uint8(code[j]);
            if (op == 0x5b) reachable = true;
            if (op >= 0x60 && op <= 0x7f) {
                j += op - 0x5f;
                continue;
            }
            if (reachable) {
                assertTrue(op != 0xf4, "DELEGATECALL");
                assertTrue(op != 0xf2, "CALLCODE");
                assertTrue(op != 0xff, "SELFDESTRUCT");
            }
            if (op == 0x00 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe || op == 0xff) reachable = false;
        }
    }
}
