// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Test-only reference Merkle tree, written independently of OpenZeppelin's `MerkleProof` so the
/// contract's verification can be checked against a second implementation. Pairs are sorted before
/// hashing, and an unpaired node at the end of a level is carried up unchanged.
library MerkleTreeLib {
    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    function nextLevel(bytes32[] memory level) internal pure returns (bytes32[] memory up) {
        uint256 n = level.length;
        up = new bytes32[]((n + 1) / 2);
        for (uint256 i; i < n; i += 2) {
            up[i / 2] = i + 1 < n ? hashPair(level[i], level[i + 1]) : level[i];
        }
    }

    function root(bytes32[] memory leaves) internal pure returns (bytes32) {
        require(leaves.length > 0, "empty tree");
        bytes32[] memory level = leaves;
        while (level.length > 1) {
            level = nextLevel(level);
        }
        return level[0];
    }

    function proof(bytes32[] memory leaves, uint256 index) internal pure returns (bytes32[] memory out) {
        require(index < leaves.length, "no such leaf");
        bytes32[] memory buffer = new bytes32[](64);
        uint256 n;
        bytes32[] memory level = leaves;
        while (level.length > 1) {
            uint256 sibling = index ^ 1;
            if (sibling < level.length) buffer[n++] = level[sibling];
            level = nextLevel(level);
            index >>= 1;
        }
        out = new bytes32[](n);
        for (uint256 i; i < n; ++i) {
            out[i] = buffer[i];
        }
    }

    function verify(bytes32[] memory proof_, bytes32 root_, bytes32 leaf) internal pure returns (bool) {
        bytes32 computed = leaf;
        for (uint256 i; i < proof_.length; ++i) {
            computed = hashPair(computed, proof_[i]);
        }
        return computed == root_;
    }
}
