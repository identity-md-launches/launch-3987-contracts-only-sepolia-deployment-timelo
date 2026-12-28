// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH15} from "../src/TimeLockMerkleDropH15.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {RefundingReceiver} from "./utils/RefundingReceiver.sol";
import {WalletGas} from "./utils/WalletGas.sol";

contract TimeLockMerkleDropH15WalletGasTest is DropFixture, WalletGas {
    address private sender = makeAddr("depositor");

    function setUp() public {
        _deployFixture();
    }

    function test_ReceiveAtWalletGas() public {
        vm.deal(sender, 1 ether);
        assertSameAtWalletGas(sender, address(live), 1 ether, "");

        vm.expectEmit(address(live));
        emit TimeLockMerkleDropH15.EthReceived(sender, 1 ether);
        vm.prank(sender);
        (bool ok,) = address(live).call{value: 1 ether}("");
        assertTrue(ok);
        assertEq(address(live).balance, 1 ether);
    }

    function test_ClaimAtWalletGasOnFreshAndPartiallyFilledWord() public {
        vm.warp(UNLOCK_AT);
        _claimAtWalletGas(0);
        vm.warp(EXPIRES_AT - 1);
        _claimAtWalletGas(29);
        assertEq(drop.claimedBitMapWord(0), 1 | (1 << 29));
    }

    /// @dev The shortest claim there is, on the unmodified bytecode: no sibling to hash.
    function test_EmptyProofClaimAtWalletGas() public {
        vm.warp(UNLOCK_AT);
        bytes memory data = abi.encodeCall(live.claim, (0, LIVE_ROOT, new bytes32[](0)));
        assertSameAtWalletGas(sender, address(live), data);
        assertFalse(live.isClaimed(0), "the gas search must leave no trace");
    }

    function _claimAtWalletGas(uint256 index) private {
        bytes32 leaf = leaves[index];
        bytes32[] memory proof = _proof(index);
        assertSameAtWalletGas(sender, address(drop), abi.encodeCall(drop.claim, (index, leaf, proof)));

        vm.prank(sender);
        drop.claim(index, leaf, proof);
        assertTrue(drop.isClaimed(index));
    }

    function test_SweepAtWalletGasIncludesRecipientAndRefund() public {
        RefundingReceiver receiver = new RefundingReceiver();
        address payable to = payable(address(receiver));
        vm.deal(address(live), 5 wei);
        vm.warp(EXPIRES_AT);

        assertSameAtWalletGas(OWNER, address(live), abi.encodeCall(live.sweepAfterExpiry, (to)));

        // Check the reference execution, including the nested receive call.
        vm.expectEmit(address(live));
        emit TimeLockMerkleDropH15.EthSwept(to, 5 wei);
        vm.expectEmit(to);
        emit RefundingReceiver.Received(address(live), 5 wei);
        vm.expectEmit(address(live));
        emit TimeLockMerkleDropH15.EthReceived(to, 2 wei);
        vm.prank(OWNER);
        live.sweepAfterExpiry(to);
        assertEq(receiver.receipts(), 1);
        assertEq(to.balance, 3 wei);
        assertEq(address(live).balance, 2 wei);
    }

    function test_EmptySweepAtWalletGasStillCallsRecipient() public {
        RefundingReceiver receiver = new RefundingReceiver();
        address payable to = payable(address(receiver));
        vm.warp(EXPIRES_AT);
        assertSameAtWalletGas(OWNER, address(live), abi.encodeCall(live.sweepAfterExpiry, (to)));

        vm.prank(OWNER);
        live.sweepAfterExpiry(to);
        assertEq(receiver.receipts(), 1);
        assertEq(to.balance, 0);
    }
}
