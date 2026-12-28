// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @dev Drives the drop through random claims, deposits, sweeps and time jumps, and predicts the
/// outcome of every call from its own bookkeeping. Any call that ends differently is recorded in
/// `violation` instead of reverting, so it cannot be lost to `fail_on_revert = false`.
contract DropHandler is Test {
    uint256 internal constant UNLOCK_AT = 1_798_675_200;
    uint256 internal constant EXPIRES_AT = 1_798_761_600;
    uint256 public constant INDEX_SPACE = 48;

    TimeLockMerkleDropH07 internal immutable DROP;
    address internal immutable OWNER;
    bytes32[] internal leaves;
    address[4] internal actors;

    struct Ghost {
        bool claimed;
        address claimant;
        bytes32 leaf;
        uint256 claimedAt;
    }

    mapping(uint256 index => Ghost ghost) internal ghosts;
    uint256 public claimCount;
    uint256 public deposited;
    uint256 public swept;
    uint256 public earliestSweepAt = type(uint256).max;
    string public violation;

    constructor(TimeLockMerkleDropH07 drop_, address owner_, bytes32[] memory leaves_) {
        DROP = drop_;
        OWNER = owner_;
        leaves = leaves_;
        actors = [makeAddr("actor0"), makeAddr("actor1"), makeAddr("actor2"), owner_];
    }

    function ghost(uint256 index) external view returns (Ghost memory) {
        return ghosts[index];
    }

    function warp(uint256 delta) external {
        vm.warp(block.timestamp + bound(delta, 0, 2 hours));
    }

    /// @dev Lands exactly on the next boundary second, never skipping one, so runs keep meeting
    /// `UNLOCK_AT - 1`, `UNLOCK_AT`, `EXPIRES_AT - 1` and `EXPIRES_AT` themselves.
    function warpToNextBoundary(uint256 seed) external {
        if (seed % 3 != 0) return;
        uint256[4] memory boundaries = [UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT - 1, EXPIRES_AT];
        for (uint256 i; i < boundaries.length; ++i) {
            if (boundaries[i] > block.timestamp) {
                vm.warp(boundaries[i]);
                return;
            }
        }
    }

    function claimValid(uint256 actorSeed, uint256 indexSeed, uint256 leafSeed) external {
        uint256 leafIndex = leafSeed % leaves.length;
        _claim(
            actors[actorSeed % 4],
            indexSeed % INDEX_SPACE,
            leaves[leafIndex],
            MerkleTreeLib.proof(leaves, leafIndex),
            true
        );
    }

    function claimInvalid(uint256 actorSeed, uint256 indexSeed, bytes32 leaf) external {
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, indexSeed % leaves.length);
        if (MerkleTreeLib.verify(proof, DROP.MERKLE_ROOT(), leaf)) return;
        _claim(actors[actorSeed % 4], indexSeed % INDEX_SPACE, leaf, proof, false);
    }

    function _claim(address actor, uint256 index, bytes32 leaf, bytes32[] memory proof, bool valid) internal {
        bytes4 expected;
        if (block.timestamp < UNLOCK_AT) expected = TimeLockMerkleDropH07.NotYetUnlocked.selector;
        else if (block.timestamp >= EXPIRES_AT) expected = TimeLockMerkleDropH07.DropExpired.selector;
        else if (ghosts[index].claimed) expected = TimeLockMerkleDropH07.AlreadyClaimed.selector;
        else if (!valid) expected = TimeLockMerkleDropH07.InvalidProof.selector;

        vm.prank(actor);
        try DROP.claim(index, leaf, proof) {
            if (expected != bytes4(0)) violation = "claim succeeded where it had to revert";
            ghosts[index] = Ghost({claimed: true, claimant: actor, leaf: leaf, claimedAt: block.timestamp});
            ++claimCount;
        } catch (bytes memory reason) {
            if (expected == bytes4(0)) violation = "claim reverted where it had to succeed";
            else if (bytes4(reason) != expected) violation = "claim reverted with the wrong error";
        }
    }

    function deposit(uint256 actorSeed, uint256 amount) external {
        amount = bound(amount, 0, 10 ether);
        address actor = actors[actorSeed % 4];
        vm.deal(actor, actor.balance + amount);
        vm.prank(actor);
        (bool sent,) = address(DROP).call{value: amount}("");
        if (!sent) violation = "deposit refused";
        else deposited += amount;
    }

    function sweep(uint256 actorSeed, uint256 toSeed) external {
        address actor = actors[actorSeed % 4];
        address payable to = payable(address(uint160(uint256(keccak256(abi.encode("sink", toSeed % 3))))));
        uint256 balance = address(DROP).balance;

        bytes4 expected;
        if (actor != OWNER) expected = TimeLockMerkleDropH07.NotOwner.selector;
        else if (block.timestamp < EXPIRES_AT) expected = TimeLockMerkleDropH07.NotExpired.selector;

        vm.prank(actor);
        try DROP.sweepAfterExpiry(to) {
            if (expected != bytes4(0)) violation = "sweep succeeded where it had to revert";
            swept += balance;
            if (block.timestamp < earliestSweepAt) earliestSweepAt = block.timestamp;
        } catch (bytes memory reason) {
            if (expected == bytes4(0)) violation = "sweep reverted where it had to succeed";
            else if (bytes4(reason) != expected) violation = "sweep reverted with the wrong error";
        }
    }
}

/// @notice Stateful invariants over random sequences of calls that cross the whole window.
contract TimeLockMerkleDropH07InvariantTest is DropFixture {
    DropHandler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new DropHandler(testDrop, LAUNCH_OWNER, leaves);
        vm.warp(UNLOCK_AT - 3 hours);
        targetContract(address(handler));
    }

    function invariant_EveryCallEndedAsPredicted() public view {
        assertEq(handler.violation(), "");
    }

    function invariant_ClaimStateMatchesTheGhostLedger() public view {
        uint256 claimed;
        for (uint256 index; index < handler.INDEX_SPACE(); ++index) {
            DropHandler.Ghost memory ghost = handler.ghost(index);
            if (ghost.claimed) {
                ++claimed;
                _assertClaimed(testDrop, index, ghost.claimant, ghost.leaf, ghost.claimedAt);
                assertGe(ghost.claimedAt, UNLOCK_AT, "claimed before unlock");
                assertLt(ghost.claimedAt, EXPIRES_AT, "claimed after expiry");
            } else {
                _assertUnclaimed(testDrop, index);
            }
        }
        assertEq(claimed, handler.claimCount());
        // Indices the handler never touches stay untouched.
        _assertUnclaimed(testDrop, handler.INDEX_SPACE());
        _assertUnclaimed(testDrop, type(uint256).max);
    }

    function invariant_EthOnlyLeavesThroughAnOwnerSweepAfterExpiry() public view {
        assertEq(address(testDrop).balance, handler.deposited() - handler.swept(), "balance not conserved");
        if (handler.swept() > 0) assertGe(handler.earliestSweepAt(), EXPIRES_AT, "swept before expiry");
        if (block.timestamp < EXPIRES_AT) assertEq(handler.swept(), 0, "swept before expiry");
    }

    function invariant_FixedFactsNeverChange() public view {
        assertEq(testDrop.totalSupply(), 0);
        assertEq(testDrop.owner(), LAUNCH_OWNER);
        assertEq(testDrop.MERKLE_ROOT(), testRoot);
        assertEq(testDrop.isWindowOpen(), block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT);
    }
}
