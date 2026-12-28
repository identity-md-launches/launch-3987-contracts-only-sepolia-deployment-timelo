// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH15} from "../src/TimeLockMerkleDropH15.sol";
import {DropFixture} from "./utils/DropFixture.sol";

contract TimeLockMerkleDropH15DeploymentTest is DropFixture {
    address payable private recipient = payable(makeAddr("sweep recipient"));

    function setUp() public {
        vm.chainId(11_155_111);
    }

    /// @dev ETH can reach the predicted address before the vault has a receive function.
    function testFuzz_PrefundedDeploymentAtAnyTimestamp(uint256 timestamp, bytes32 salt, uint64 amountSeed) public {
        vm.warp(timestamp);
        bytes32 initHash = keccak256(type(TimeLockMerkleDropH15).creationCode);
        address predicted = vm.computeCreate2Address(salt, initHash, address(this));
        uint256 amount = uint256(amountSeed) + 1;
        (bool funded,) = predicted.call{value: amount}("");
        assertTrue(funded);

        live = new TimeLockMerkleDropH15{salt: salt}();
        assertEq(address(live), predicted);
        assertEq(live.owner(), OWNER);
        assertEq(live.MERKLE_ROOT(), LIVE_ROOT);
        assertEq(live.symbol(), "TLMD15");
        assertEq(live.totalSupply(), 0);
        assertEq(live.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);

        if (timestamp < EXPIRES_AT) {
            vm.expectRevert(TimeLockMerkleDropH15.NotYetExpired.selector);
            vm.prank(OWNER);
            live.sweepAfterExpiry(recipient);
            vm.warp(EXPIRES_AT);
        }
        // The deploying factory also funded the address. Neither role grants it sweep rights.
        vm.expectRevert(TimeLockMerkleDropH15.NotOwner.selector);
        live.sweepAfterExpiry(recipient);
        assertEq(predicted.balance, amount);
        vm.prank(OWNER);
        live.sweepAfterExpiry(recipient);
        assertEq(predicted.balance, 0);
        assertEq(recipient.balance, amount);
    }

    function test_ClockWithUnlockInLow64BitsDoesNotReopenDrop() public {
        vm.warp((uint256(1) << 64) + UNLOCK_AT);
        live = new TimeLockMerkleDropH15();
        assertFalse(live.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH15.DropExpired.selector);
        live.claim(0, bytes32(0), new bytes32[](0));
    }

    function test_OwnerCannotPauseMintOrChangeDeploymentParameters() public {
        vm.warp(UNLOCK_AT);
        live = new TimeLockMerkleDropH15();
        _rejectOwnerCall(abi.encodeWithSignature("pause()"));
        _rejectOwnerCall(abi.encodeWithSignature("mint(address,uint256)", recipient, 1));
        _rejectOwnerCall(abi.encodeWithSignature("transferOwnership(address)", recipient));
        _rejectOwnerCall(abi.encodeWithSignature("setMerkleRoot(bytes32)", ~LIVE_ROOT));
        _rejectOwnerCall(abi.encodeWithSignature("upgradeToAndCall(address,bytes)", address(this), bytes("")));
        assertTrue(live.isWindowOpen());
        assertEq(live.totalSupply(), 0);
        assertEq(live.owner(), OWNER);
        assertEq(live.MERKLE_ROOT(), LIVE_ROOT);
    }

    function _rejectOwnerCall(bytes memory data) private {
        vm.prank(OWNER);
        (bool ok,) = address(live).call(data);
        assertFalse(ok, "unexpected privileged entry point");
    }
}
