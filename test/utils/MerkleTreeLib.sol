// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Test-only Merkle tree builder compatible with OpenZeppelin `MerkleProof`: nodes are the
/// keccak256 of their two children in sorted order, and an unpaired node is carried up unchanged.
library MerkleTreeLib {
    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        // abi.encode of two bytes32 is their 64-byte concatenation, which is what OpenZeppelin hashes.
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    function root(bytes32[] memory leaves) internal pure returns (bytes32 computed) {
        (computed,) = _walk(leaves, type(uint256).max);
    }

    function proof(bytes32[] memory leaves, uint256 position) internal pure returns (bytes32[] memory path) {
        require(position < leaves.length, "MerkleTreeLib: no such leaf");
        (, path) = _walk(leaves, position);
    }

    function _walk(bytes32[] memory leaves, uint256 position)
        private
        pure
        returns (bytes32 computed, bytes32[] memory path)
    {
        uint256 n = leaves.length;
        require(n != 0, "MerkleTreeLib: empty tree");
        bytes32[] memory layer = new bytes32[](n);
        for (uint256 i; i < n; ++i) {
            layer[i] = leaves[i];
        }

        bool track = position < n;
        bytes32[] memory buffer = new bytes32[](256);
        uint256 depth;
        while (n > 1) {
            if (track) {
                uint256 sibling = position ^ 1;
                if (sibling < n) buffer[depth++] = layer[sibling];
                position >>= 1;
            }
            uint256 half = n >> 1;
            for (uint256 i; i < half; ++i) {
                layer[i] = hashPair(layer[2 * i], layer[2 * i + 1]);
            }
            if (n & 1 == 1) {
                layer[half] = layer[n - 1];
                n = half + 1;
            } else {
                n = half;
            }
        }

        computed = layer[0];
        path = new bytes32[](depth);
        for (uint256 i; i < depth; ++i) {
            path[i] = buffer[i];
        }
    }
}
