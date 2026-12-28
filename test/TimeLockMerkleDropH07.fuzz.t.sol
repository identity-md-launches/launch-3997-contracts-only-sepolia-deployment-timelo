// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @notice Property tests over time, indices, callers, leaves and proofs.
contract TimeLockMerkleDropH07FuzzTest is DropFixture {
    mapping(uint256 index => bool claimed) internal seen;

    /*//////////////////////////////////////////////////////////////
                                  TIME
    //////////////////////////////////////////////////////////////*/

    function testFuzz_IsWindowOpenMatchesTheDefinition(uint256 timestamp) public {
        vm.warp(timestamp);
        assertEq(drop.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);
    }

    function testFuzz_IsWindowOpenNearTheBoundaries(uint256 offset, bool aroundExpiry) public {
        offset = bound(offset, 0, 7200);
        uint256 timestamp = (aroundExpiry ? EXPIRES_AT : UNLOCK_AT) - 3600 + offset;
        vm.warp(timestamp);
        assertEq(drop.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);
    }

    function testFuzz_ClaimAlwaysRevertsBeforeUnlock(uint256 timestamp, uint256 index, uint256 leafSeed, address caller)
        public
    {
        timestamp = bound(timestamp, 0, UNLOCK_AT - 1);
        uint256 leafIndex = bound(leafSeed, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = proofFor(leafIndex);
        vm.warp(timestamp);

        vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        vm.prank(caller);
        testDrop.claim(index, leaves[leafIndex], proof);

        _assertUnclaimed(testDrop, index);
    }

    function testFuzz_ClaimAlwaysRevertsFromExpiry(uint256 timestamp, uint256 index, uint256 leafSeed, address caller)
        public
    {
        timestamp = bound(timestamp, EXPIRES_AT, type(uint256).max);
        uint256 leafIndex = bound(leafSeed, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = proofFor(leafIndex);
        vm.warp(timestamp);

        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        vm.prank(caller);
        testDrop.claim(index, leaves[leafIndex], proof);

        _assertUnclaimed(testDrop, index);
    }

    function testFuzz_ClaimSucceedsOnceAnywhereInTheWindow(
        uint256 timestamp,
        uint256 index,
        uint256 leafSeed,
        address caller,
        address second
    ) public {
        timestamp = bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1);
        uint256 leafIndex = bound(leafSeed, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = proofFor(leafIndex);
        vm.warp(timestamp);

        vm.expectEmit(address(testDrop));
        emit TimeLockMerkleDropH07.DropClaimed(DROP_HOUR, index, caller, leaves[leafIndex], uint64(timestamp));
        vm.prank(caller);
        testDrop.claim(index, leaves[leafIndex], proof);
        _assertClaimed(testDrop, index, caller, leaves[leafIndex], timestamp);

        // Any later attempt on the index inside the window fails and leaves the record alone.
        uint256 later = bound(uint256(keccak256(abi.encode(timestamp, index))), timestamp, EXPIRES_AT - 1);
        vm.warp(later);
        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        vm.prank(second);
        testDrop.claim(index, leaves[leafIndex], proof);
        _assertClaimed(testDrop, index, caller, leaves[leafIndex], timestamp);
    }

    /*//////////////////////////////////////////////////////////////
                                 PROOFS
    //////////////////////////////////////////////////////////////*/

    function testFuzz_VerifyLeafMatchesAnIndependentImplementation(bytes32 leaf, bytes32[] memory proof) public view {
        assertEq(testDrop.verifyLeaf(leaf, proof), MerkleTreeLib.verify(proof, testRoot, leaf));
        assertEq(drop.verifyLeaf(leaf, proof), MerkleTreeLib.verify(proof, PRODUCTION_ROOT, leaf));
    }

    function testFuzz_ArbitraryLeafAndProofAreRejected(
        uint256 timestamp,
        uint256 index,
        bytes32 leaf,
        bytes32[] memory proof
    ) public {
        vm.assume(!MerkleTreeLib.verify(proof, testRoot, leaf));
        vm.assume(!MerkleTreeLib.verify(proof, PRODUCTION_ROOT, leaf));
        vm.warp(bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1));

        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        testDrop.claim(index, leaf, proof);
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        drop.claim(index, leaf, proof);

        _assertUnclaimed(testDrop, index);
        _assertUnclaimed(drop, index);
    }

    function testFuzz_TamperedProofIsRejected(uint256 leafSeed, uint256 position, uint256 flip, uint256 index) public {
        uint256 leafIndex = bound(leafSeed, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = proofFor(leafIndex);
        position = bound(position, 0, proof.length - 1);
        flip = bound(flip, 1, type(uint256).max);
        proof[position] ^= bytes32(flip);
        vm.warp(UNLOCK_AT);

        assertFalse(testDrop.verifyLeaf(leaves[leafIndex], proof));
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        testDrop.claim(index, leaves[leafIndex], proof);
        _assertUnclaimed(testDrop, index);
    }

    function testFuzz_TamperedLeafIsRejected(uint256 leafSeed, uint256 flip, uint256 index) public {
        uint256 leafIndex = bound(leafSeed, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = proofFor(leafIndex);
        bytes32 leaf = leaves[leafIndex] ^ bytes32(bound(flip, 1, type(uint256).max));
        vm.warp(UNLOCK_AT);

        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        testDrop.claim(index, leaf, proof);
        _assertUnclaimed(testDrop, index);
    }

    function testFuzz_EveryLeafOfAnyTreeSizeHasAProofTheLibraryAccepts(uint256 size, uint256 pick) public pure {
        // Guards the test tree builder itself, for every shape of tree up to 64 leaves.
        size = bound(size, 1, 64);
        bytes32[] memory tree = new bytes32[](size);
        for (uint256 i; i < size; ++i) {
            tree[i] = keccak256(abi.encode("tree", size, i));
        }
        pick = bound(pick, 0, size - 1);
        assertTrue(MerkleTreeLib.verify(MerkleTreeLib.proof(tree, pick), MerkleTreeLib.root(tree), tree[pick]));
    }

    /*//////////////////////////////////////////////////////////////
                                 BITMAP
    //////////////////////////////////////////////////////////////*/

    function testFuzz_BitmapMarksExactlyTheClaimedIndices(uint256[] memory indices, uint256 probe) public {
        vm.warp(UNLOCK_AT);
        uint256 count = indices.length < 32 ? indices.length : 32;

        for (uint256 i; i < count; ++i) {
            uint256 leafIndex = i % LEAF_COUNT;
            bytes32[] memory proof = proofFor(leafIndex);
            if (seen[indices[i]]) {
                vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
                testDrop.claim(indices[i], leaves[leafIndex], proof);
            } else {
                testDrop.claim(indices[i], leaves[leafIndex], proof);
                seen[indices[i]] = true;
            }
        }

        for (uint256 i; i < count; ++i) {
            uint256 index = indices[i];
            assertTrue(testDrop.isClaimed(index));
            // Neighbouring bits of the same word, and the same bit of the neighbouring words.
            uint256[4] memory near;
            unchecked {
                near = [index ^ 1, index ^ 0x80, index + 256, index - 256];
            }
            for (uint256 k; k < near.length; ++k) {
                assertEq(testDrop.isClaimed(near[k]), seen[near[k]], "neighbour bit disturbed");
            }
        }
        assertEq(testDrop.isClaimed(probe), seen[probe], "unrelated index disturbed");
    }

    /*//////////////////////////////////////////////////////////////
                                  SWEEP
    //////////////////////////////////////////////////////////////*/

    function testFuzz_SweepAlwaysRevertsForNonOwner(
        address caller,
        uint256 timestamp,
        address payable to,
        uint96 amount
    ) public {
        vm.assume(caller != LAUNCH_OWNER);
        vm.deal(address(drop), amount);
        vm.warp(timestamp);

        vm.expectRevert(TimeLockMerkleDropH07.NotOwner.selector);
        vm.prank(caller);
        drop.sweepAfterExpiry(to);

        assertEq(address(drop).balance, amount);
    }

    function testFuzz_SweepAlwaysRevertsBeforeExpiry(uint256 timestamp, uint256 toSeed, uint96 amount) public {
        timestamp = bound(timestamp, 0, EXPIRES_AT - 1);
        address payable to = payable(address(uint160(uint256(keccak256(abi.encode("to", toSeed))))));
        vm.deal(address(drop), amount);
        vm.warp(timestamp);

        vm.expectRevert(TimeLockMerkleDropH07.NotExpired.selector);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(to);

        assertEq(address(drop).balance, amount);
        assertEq(to.balance, 0);
    }

    function testFuzz_SweepFromExpiryMovesExactlyTheBalance(uint256 timestamp, uint256 toSeed, uint96 amount) public {
        timestamp = bound(timestamp, EXPIRES_AT, type(uint256).max);
        address payable to = payable(address(uint160(uint256(keccak256(abi.encode("to", toSeed))))));
        vm.deal(address(drop), amount);
        vm.warp(timestamp);

        vm.expectEmit(address(drop));
        emit TimeLockMerkleDropH07.SweptAfterExpiry(to, amount);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(to);

        assertEq(address(drop).balance, 0);
        assertEq(to.balance, amount);
    }
}
