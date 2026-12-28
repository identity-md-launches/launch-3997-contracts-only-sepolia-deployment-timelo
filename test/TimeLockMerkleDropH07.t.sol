// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @notice Unit tests for the constants, the views and `claim`, at every window boundary.
contract TimeLockMerkleDropH07Test is DropFixture {
    /*//////////////////////////////////////////////////////////////
                          CONSTANTS AND FIXTURE
    //////////////////////////////////////////////////////////////*/

    function test_ConstantsMatchTheBrief() public view {
        assertEq(drop.DROP_HOUR(), 7);
        assertEq(drop.UNLOCK_AT(), 1_798_675_200);
        assertEq(drop.EXPIRES_AT(), 1_798_761_600);
        assertEq(uint256(drop.EXPIRES_AT()) - uint256(drop.UNLOCK_AT()), 86_400, "window is not 24 hours");
        assertEq(drop.MERKLE_ROOT(), 0x061ddb10b7a1203c5c58bf64c42ab1159e1bcb2a8964c4ed40f7a50105d4ace9);
        assertEq(drop.symbol(), "TLMD07");
        assertEq(drop.totalSupply(), 0);
    }

    function test_OwnerIsTheLaunchOwnerAndNotTheDeployer() public view {
        assertEq(drop.OWNER(), LAUNCH_OWNER);
        assertEq(drop.owner(), LAUNCH_OWNER);
        assertTrue(drop.owner() != address(this), "deployer became owner");
        assertTrue(drop.owner() != address(0));
    }

    function test_TestDropIsProductionBytecodeWithOnlyTheRootReplaced() public view {
        bytes memory production = address(drop).code;
        bytes memory patched = address(testDrop).code;
        assertEq(production.length, patched.length);

        uint256 differing;
        for (uint256 i; i < production.length; ++i) {
            if (production[i] != patched[i]) ++differing;
        }
        // Only root bytes differ: at most 32 per occurrence, and at least one byte overall.
        assertGt(differing, 0);
        assertLe(differing, 32 * rootOccurrences);

        assertEq(testDrop.MERKLE_ROOT(), testRoot);
        assertEq(testDrop.DROP_HOUR(), DROP_HOUR);
        assertEq(testDrop.UNLOCK_AT(), UNLOCK_AT);
        assertEq(testDrop.EXPIRES_AT(), EXPIRES_AT);
        assertEq(testDrop.owner(), LAUNCH_OWNER);
    }

    function test_TotalSupplyStaysZeroAfterClaims() public {
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        testDrop.claim(0, leaves[0], proofFor(0));
        assertEq(testDrop.totalSupply(), 0);
    }

    function test_UnknownSelectorReverts() public {
        (bool ok,) = address(drop).call(abi.encodeWithSignature("pause()"));
        assertFalse(ok, "contract has a fallback");
        (ok,) = address(drop).call(abi.encodeWithSignature("transferOwnership(address)", address(this)));
        assertFalse(ok, "ownership is transferable");
        (ok,) = address(drop).call(abi.encodeWithSignature("renounceOwnership()"));
        assertFalse(ok, "ownership is renounceable");
    }

    /*//////////////////////////////////////////////////////////////
                              isWindowOpen
    //////////////////////////////////////////////////////////////*/

    function test_IsWindowOpenAtEachBoundary() public {
        vm.warp(0);
        assertFalse(drop.isWindowOpen());
        vm.warp(UNLOCK_AT - 1);
        assertFalse(drop.isWindowOpen());
        vm.warp(UNLOCK_AT);
        assertTrue(drop.isWindowOpen());
        vm.warp(UNLOCK_AT + 43_200);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRES_AT - 1);
        assertTrue(drop.isWindowOpen());
        vm.warp(EXPIRES_AT);
        assertFalse(drop.isWindowOpen());
        vm.warp(EXPIRES_AT + 1);
        assertFalse(drop.isWindowOpen());
    }

    /*//////////////////////////////////////////////////////////////
                         CLAIM: WINDOW BOUNDARIES
    //////////////////////////////////////////////////////////////*/

    function test_ClaimRevertsOneSecondBeforeUnlock() public {
        vm.warp(UNLOCK_AT - 1);
        bytes32[] memory proof = proofFor(3);

        vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        vm.prank(alice);
        testDrop.claim(3, leaves[3], proof);

        _assertUnclaimed(testDrop, 3);
    }

    function test_ClaimRevertsLongBeforeUnlock() public {
        vm.warp(1);
        bytes32[] memory proof = proofFor(3);
        vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        testDrop.claim(3, leaves[3], proof);
    }

    function test_ClaimSucceedsExactlyAtUnlock() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = proofFor(3);

        vm.expectEmit(address(testDrop));
        emit TimeLockMerkleDropH07.DropClaimed(DROP_HOUR, 3, alice, leaves[3], uint64(UNLOCK_AT));
        vm.prank(alice);
        testDrop.claim(3, leaves[3], proof);

        _assertClaimed(testDrop, 3, alice, leaves[3], UNLOCK_AT);
    }

    function test_ClaimSucceedsOneSecondBeforeExpiry() public {
        vm.warp(EXPIRES_AT - 1);
        bytes32[] memory proof = proofFor(10);

        vm.expectEmit(address(testDrop));
        emit TimeLockMerkleDropH07.DropClaimed(DROP_HOUR, 10, bob, leaves[10], uint64(EXPIRES_AT - 1));
        vm.prank(bob);
        testDrop.claim(10, leaves[10], proof);

        _assertClaimed(testDrop, 10, bob, leaves[10], EXPIRES_AT - 1);
    }

    function test_ClaimRevertsExactlyAtExpiry() public {
        vm.warp(EXPIRES_AT);
        bytes32[] memory proof = proofFor(3);

        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        vm.prank(alice);
        testDrop.claim(3, leaves[3], proof);

        _assertUnclaimed(testDrop, 3);
    }

    function test_ClaimRevertsLongAfterExpiry() public {
        bytes32[] memory proof = proofFor(3);

        vm.warp(EXPIRES_AT + 1);
        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        testDrop.claim(3, leaves[3], proof);

        vm.warp(uint256(type(uint64).max) + 1);
        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        testDrop.claim(3, leaves[3], proof);
    }

    function test_ClaimIsOpenForTheWholeWindowAndClosedOutside() public {
        // One claim per leaf, spread over the window from its first second to its last.
        for (uint256 i; i < LEAF_COUNT; ++i) {
            uint256 at = UNLOCK_AT + (i * 86_399) / (LEAF_COUNT - 1);
            vm.warp(at);
            vm.prank(recipientFor(i));
            testDrop.claim(i, leaves[i], proofFor(i));
            _assertClaimed(testDrop, i, recipientFor(i), leaves[i], at);
        }
        (,, uint64 lastAt) = testDrop.claimRecord(LEAF_COUNT - 1);
        assertEq(lastAt, EXPIRES_AT - 1);
    }

    /*//////////////////////////////////////////////////////////////
                            CLAIM: DUPLICATES
    //////////////////////////////////////////////////////////////*/

    function test_DuplicateClaimBySameAccountReverts() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = proofFor(5);
        vm.startPrank(alice);
        testDrop.claim(5, leaves[5], proof);

        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        testDrop.claim(5, leaves[5], proof);
        vm.stopPrank();
    }

    function test_DuplicateClaimByAnotherAccountRevertsAndKeepsTheRecord() public {
        vm.warp(UNLOCK_AT + 100);
        bytes32[] memory proof = proofFor(5);
        vm.prank(alice);
        testDrop.claim(5, leaves[5], proof);

        vm.warp(UNLOCK_AT + 200);
        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        vm.prank(bob);
        testDrop.claim(5, leaves[5], proof);

        // A different, equally valid leaf cannot overwrite the index either.
        bytes32[] memory otherProof = proofFor(6);
        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        vm.prank(bob);
        testDrop.claim(5, leaves[6], otherProof);

        _assertClaimed(testDrop, 5, alice, leaves[5], UNLOCK_AT + 100);
    }

    function test_DuplicateClaimAtLastSecondReverts() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = proofFor(5);
        vm.prank(alice);
        testDrop.claim(5, leaves[5], proof);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        vm.prank(alice);
        testDrop.claim(5, leaves[5], proof);
    }

    /*//////////////////////////////////////////////////////////////
                           CLAIM: CHECK ORDER
    //////////////////////////////////////////////////////////////*/

    function test_TimeChecksComeBeforeProofAndClaimChecks() public {
        bytes32[] memory proof = proofFor(5);

        // Before unlock, even a nonsense leaf reports the time lock.
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        testDrop.claim(5, bytes32(uint256(1)), proof);

        vm.warp(UNLOCK_AT);
        testDrop.claim(5, leaves[5], proof);

        // After expiry, an already claimed index and a nonsense leaf both report expiry.
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        testDrop.claim(5, leaves[5], proof);
        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        testDrop.claim(6, bytes32(uint256(1)), proof);
    }

    function test_AlreadyClaimedComesBeforeInvalidProof() public {
        vm.warp(UNLOCK_AT);
        testDrop.claim(5, leaves[5], proofFor(5));

        vm.expectRevert(TimeLockMerkleDropH07.AlreadyClaimed.selector);
        testDrop.claim(5, bytes32(uint256(1)), _noProof());
    }

    /*//////////////////////////////////////////////////////////////
                          CLAIM: INVALID PROOFS
    //////////////////////////////////////////////////////////////*/

    function test_InvalidProofVariantsRevertAndChangeNothing() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory good = proofFor(2);

        // A leaf that is not in the tree.
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        testDrop.claim(2, keccak256("not a leaf"), good);

        // A real leaf with another leaf's proof.
        bytes32[] memory other = proofFor(7);
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        testDrop.claim(2, leaves[2], other);

        // A real leaf with no proof at all.
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        testDrop.claim(2, leaves[2], _noProof());

        // A truncated proof.
        bytes32[] memory truncated = new bytes32[](good.length - 1);
        for (uint256 i; i < truncated.length; ++i) {
            truncated[i] = good[i];
        }
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        testDrop.claim(2, leaves[2], truncated);

        // A proof with one element too many.
        bytes32[] memory extended = new bytes32[](good.length + 1);
        for (uint256 i; i < good.length; ++i) {
            extended[i] = good[i];
        }
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        testDrop.claim(2, leaves[2], extended);

        // A proof with one flipped bit.
        bytes32[] memory flipped = proofFor(2);
        flipped[1] ^= bytes32(uint256(1));
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        testDrop.claim(2, leaves[2], flipped);

        // The zero leaf.
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        testDrop.claim(2, bytes32(0), good);

        _assertUnclaimed(testDrop, 2);

        // The index is still claimable with the genuine proof.
        testDrop.claim(2, leaves[2], good);
        assertTrue(testDrop.isClaimed(2));
    }

    function test_ProductionRootRejectsTheTestTree() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = proofFor(0);
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        drop.claim(0, leaves[0], proof);
        assertFalse(drop.verifyLeaf(leaves[0], proof));
    }

    function test_ClaimRejectsEth() public {
        vm.warp(UNLOCK_AT);
        vm.deal(alice, 1 ether);
        bytes memory data = abi.encodeCall(testDrop.claim, (0, leaves[0], proofFor(0)));
        vm.prank(alice);
        (bool ok,) = address(testDrop).call{value: 1}(data);
        assertFalse(ok, "claim accepted ETH");
        _assertUnclaimed(testDrop, 0);
    }

    /*//////////////////////////////////////////////////////////////
                         CLAIM: BITMAP AND RECORDS
    //////////////////////////////////////////////////////////////*/

    function test_ClaimsAcrossBitmapWordsDoNotDisturbNeighbours() public {
        vm.warp(UNLOCK_AT);
        uint256[6] memory indices = [uint256(0), 255, 256, 257, 1 << 200, type(uint256).max];
        for (uint256 i; i < indices.length; ++i) {
            vm.prank(alice);
            testDrop.claim(indices[i], leaves[i], proofFor(i));
        }
        for (uint256 i; i < indices.length; ++i) {
            _assertClaimed(testDrop, indices[i], alice, leaves[i], UNLOCK_AT);
        }
        _assertUnclaimed(testDrop, 1);
        _assertUnclaimed(testDrop, 254);
        _assertUnclaimed(testDrop, 258);
        _assertUnclaimed(testDrop, 511);
        _assertUnclaimed(testDrop, 512);
        _assertUnclaimed(testDrop, (1 << 200) + 1);
        _assertUnclaimed(testDrop, type(uint256).max - 1);
    }

    function test_ClaimRecordIsZeroWhileUnclaimed() public view {
        _assertUnclaimed(drop, 0);
        _assertUnclaimed(drop, 7);
        _assertUnclaimed(drop, type(uint256).max);
    }

    function test_ClaimsOnOneInstanceDoNotAffectAnother() public {
        vm.warp(UNLOCK_AT);
        testDrop.claim(4, leaves[4], proofFor(4));
        _assertUnclaimed(drop, 4);
    }

    /*//////////////////////////////////////////////////////////////
                               verifyLeaf
    //////////////////////////////////////////////////////////////*/

    function test_VerifyLeafAcceptsEveryLeafOfTheTree() public view {
        for (uint256 i; i < LEAF_COUNT; ++i) {
            assertTrue(testDrop.verifyLeaf(leaves[i], proofFor(i)), "genuine leaf rejected");
            assertFalse(testDrop.verifyLeaf(leaves[i], proofFor((i + 1) % LEAF_COUNT)), "wrong proof accepted");
        }
        assertFalse(testDrop.verifyLeaf(keccak256("not a leaf"), proofFor(0)));
    }

    function test_VerifyLeafIgnoresTimeAndClaimState() public {
        bytes32[] memory proof = proofFor(1);

        vm.warp(UNLOCK_AT - 1);
        assertTrue(testDrop.verifyLeaf(leaves[1], proof));

        vm.warp(UNLOCK_AT);
        testDrop.claim(1, leaves[1], proof);
        assertTrue(testDrop.verifyLeaf(leaves[1], proof));

        vm.warp(EXPIRES_AT + 1);
        assertTrue(testDrop.verifyLeaf(leaves[1], proof));
    }

    /*//////////////////////////////////////////////////////////////
          DOCUMENTED LIMITATIONS OF THE REQUESTED INTERFACE
    //////////////////////////////////////////////////////////////*/

    // These tests pin down behaviour the README lists under "Known limitations". They are not
    // endorsements: they exist so nobody mistakes the claim record for more than it is.

    function test_Limitation_LeafIsNotBoundToIndexOrCaller() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = proofFor(0);

        // The same leaf verifies under any number of indices, for any caller.
        vm.prank(stranger);
        testDrop.claim(0, leaves[0], proof);
        vm.prank(stranger);
        testDrop.claim(9_999, leaves[0], proof);

        _assertClaimed(testDrop, 0, stranger, leaves[0], UNLOCK_AT);
        _assertClaimed(testDrop, 9_999, stranger, leaves[0], UNLOCK_AT);
        assertTrue(stranger != recipientFor(0));
    }

    function test_Limitation_InnerNodeVerifiesWithAShorterProof() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory full = proofFor(0);
        bytes32 innerNode = MerkleTreeLib.hashPair(leaves[0], leaves[1]);
        bytes32[] memory shorter = new bytes32[](full.length - 1);
        for (uint256 i; i < shorter.length; ++i) {
            shorter[i] = full[i + 1];
        }

        assertTrue(testDrop.verifyLeaf(innerNode, shorter));
        vm.prank(stranger);
        testDrop.claim(42, innerNode, shorter);
        _assertClaimed(testDrop, 42, stranger, innerNode, UNLOCK_AT);
    }

    /// @dev The root is public and verifies as its own leaf with an empty proof. `verifyLeaf` reports
    /// that (it is `MerkleProof.verify`), but `claim` refuses an empty proof at every point of the
    /// window, so nobody can occupy an index without knowing a leaf.
    function test_ProductionRootWithEmptyProofCannotClaimAcrossTheWindow() public {
        assertTrue(drop.verifyLeaf(PRODUCTION_ROOT, _noProof()));

        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH07.NotYetUnlocked.selector);
        drop.claim(0, PRODUCTION_ROOT, _noProof());

        uint256[4] memory times = [UNLOCK_AT, UNLOCK_AT + 1, UNLOCK_AT + 43_200, EXPIRES_AT - 1];
        uint256[4] memory indices = [uint256(0), 7, 256, type(uint256).max];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
            vm.prank(alice);
            drop.claim(indices[i], PRODUCTION_ROOT, _noProof());
            _assertUnclaimed(drop, indices[i]);
        }

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH07.DropExpired.selector);
        drop.claim(2, PRODUCTION_ROOT, _noProof());
        _assertUnclaimed(drop, 2);
    }

    function test_TestRootWithEmptyProofCannotClaimAndTheHolderStillCan() public {
        vm.warp(UNLOCK_AT);
        assertTrue(testDrop.verifyLeaf(testRoot, _noProof()));
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        vm.prank(stranger);
        testDrop.claim(0, testRoot, _noProof());
        _assertUnclaimed(testDrop, 0);

        vm.prank(recipientFor(0));
        testDrop.claim(0, leaves[0], proofFor(0));
        _assertClaimed(testDrop, 0, recipientFor(0), leaves[0], UNLOCK_AT);
    }

    function testFuzz_EmptyProofIsAlwaysRefused(bytes32 leaf, uint256 index, address caller, uint256 offset) public {
        vm.warp(UNLOCK_AT + bound(offset, 0, EXPIRES_AT - UNLOCK_AT - 1));
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        vm.prank(caller);
        drop.claim(index, leaf, _noProof());
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        vm.prank(caller);
        testDrop.claim(index, leaf, _noProof());
    }
}
