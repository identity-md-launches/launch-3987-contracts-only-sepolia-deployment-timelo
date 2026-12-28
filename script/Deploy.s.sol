// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {TimeLockMerkleDropH15} from "../src/TimeLockMerkleDropH15.sol";

/// @notice Reviewable reference deployment. The IdentityMD launch deploys the contract from its built
/// bytecode through its own factory; this script exists for local rehearsal (anvil, a fork) and for an
/// operator who wants to deploy a copy by hand. It reads no environment variable and no file: the contract
/// has no constructor arguments and nothing in it depends on who deploys it.
contract Deploy is Script {
    /// @notice Deploys the vault. Tests call this directly.
    function deploy() public returns (TimeLockMerkleDropH15 drop) {
        drop = new TimeLockMerkleDropH15();
    }

    /// @notice `forge script script/Deploy.s.sol` entry point: broadcasts `deploy()` with whichever
    /// account the operator passes on the command line.
    function run() external returns (TimeLockMerkleDropH15 drop) {
        vm.startBroadcast();
        drop = deploy();
        vm.stopBroadcast();
    }
}
