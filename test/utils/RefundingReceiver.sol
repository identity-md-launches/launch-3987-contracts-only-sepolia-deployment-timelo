// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @dev The storage write needs more than a transfer stipend. A refund during the
/// callback is a new deposit, available to the owner on the next sweep.
contract RefundingReceiver {
    uint256 public receipts;

    event Received(address indexed sender, uint256 amount);

    receive() external payable {
        ++receipts;
        emit Received(msg.sender, msg.value);

        uint256 refund = msg.value / 2;
        if (refund != 0) {
            (bool ok,) = msg.sender.call{value: refund}("");
            require(ok, "refund failed");
        }
    }
}
