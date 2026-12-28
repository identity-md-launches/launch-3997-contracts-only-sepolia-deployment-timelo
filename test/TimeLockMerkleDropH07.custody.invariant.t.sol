// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

contract RefusingSink {
    receive() external payable {
        revert("refused");
    }
}

/// @dev Tries to sweep and to claim every time it is paid.
contract HostileSink {
    TimeLockMerkleDropH07 internal immutable DROP;
    bytes32 internal immutable LEAF;
    bytes32[] internal proof;
    uint256 public attempts;
    bool public gotThrough;

    constructor(TimeLockMerkleDropH07 drop_, bytes32 leaf_, bytes32[] memory proof_) {
        DROP = drop_;
        LEAF = leaf_;
        proof = proof_;
    }

    receive() external payable {
        ++attempts;
        try DROP.sweepAfterExpiry(payable(address(this))) {
            gotThrough = true;
        } catch {}
        try DROP.claim(777, LEAF, proof) {
            gotThrough = true;
        } catch {}
    }
}

/// @dev Random claims, plain and forced deposits, and sweeps by anyone to friendly, refusing,
/// re-entering, zero and self recipients. A wrong outcome is kept in `violation`.
contract CustodyHandler is Test {
    uint256 internal constant UNLOCK_AT = 1_798_675_200;
    uint256 internal constant EXPIRES_AT = 1_798_761_600;

    TimeLockMerkleDropH07 internal immutable DROP;
    address internal immutable OWNER;
    HostileSink public immutable HOSTILE;
    address internal immutable REFUSER;

    bytes32[] internal leaves;
    address[3] internal actors;
    address[6] internal sinks;

    /// @dev Both ends of bitmap words, the middle of one, and the top of the index range.
    uint256[12] internal indices =
        [0, 1, 127, 128, 255, 256, 257, 511, 512, 1 << 128, type(uint256).max - 1, type(uint256).max];

    mapping(uint256 index => bytes32 digest) public recordDigest;
    uint256 public claims;
    uint256 public ethIn;
    uint256 public ethOut;
    uint256 public paidSweeps;
    uint256 public refusedSweeps;
    uint256 public refusedClaims;
    uint256 public refusedRootClaims;
    string public violation;

    constructor(TimeLockMerkleDropH07 drop_, address owner_, bytes32[] memory leaves_) {
        DROP = drop_;
        OWNER = owner_;
        leaves = leaves_;
        HOSTILE = new HostileSink(drop_, leaves_[0], MerkleTreeLib.proof(leaves_, 0));
        REFUSER = address(new RefusingSink());
        actors = [makeAddr("custody0"), makeAddr("custody1"), owner_];
        sinks = [makeAddr("sink0"), makeAddr("sink1"), address(HOSTILE), REFUSER, address(drop_), address(0)];
    }

    function indexAt(uint256 i) external view returns (uint256) {
        return indices[i];
    }

    function indexCount() external view returns (uint256) {
        return indices.length;
    }

    function actorAt(uint256 i) external view returns (address) {
        return actors[i];
    }

    function sinkBalances() external view returns (uint256) {
        return sinks[0].balance + sinks[1].balance + sinks[2].balance;
    }

    /// @dev One call in four lands on the next boundary second; the others move up to four hours.
    function warp(uint256 seed) external {
        uint256 step = bound(seed >> 2, 0, 4 hours);
        if (seed % 4 == 0) {
            uint256[4] memory edges = [UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT - 1, EXPIRES_AT];
            for (uint256 i; i < edges.length; ++i) {
                if (edges[i] > block.timestamp) {
                    vm.warp(edges[i]);
                    return;
                }
            }
        }
        vm.warp(block.timestamp + step);
    }

    function claim(uint256 actorSeed, uint256 indexSeed, uint256 leafSeed, bool tamper) external {
        uint256 index = indices[indexSeed % indices.length];
        uint256 leafIndex = leafSeed % leaves.length;
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, leafIndex);
        if (tamper) proof[0] = ~proof[0];

        bytes4 expected;
        if (block.timestamp < UNLOCK_AT) expected = TimeLockMerkleDropH07.NotYetUnlocked.selector;
        else if (block.timestamp >= EXPIRES_AT) expected = TimeLockMerkleDropH07.DropExpired.selector;
        else if (recordDigest[index] != 0) expected = TimeLockMerkleDropH07.AlreadyClaimed.selector;
        else if (tamper) expected = TimeLockMerkleDropH07.InvalidProof.selector;

        address actor = actors[actorSeed % actors.length];
        vm.prank(actor);
        (bool ok, bytes memory reason) =
            address(DROP).call(abi.encodeCall(DROP.claim, (index, leaves[leafIndex], proof)));
        _judge("claim", ok, reason, expected);
        if (ok) {
            recordDigest[index] = keccak256(abi.encode(actor, leaves[leafIndex], uint64(block.timestamp)));
            ++claims;
        } else {
            ++refusedClaims;
        }
    }

    /// @dev The root is public and verifies as its own leaf with an empty proof. It must never take an
    /// index, whatever came before.
    function claimWithRoot(uint256 actorSeed, uint256 indexSeed) external {
        uint256 index = indices[indexSeed % indices.length];

        bytes4 expected = TimeLockMerkleDropH07.InvalidProof.selector;
        if (block.timestamp < UNLOCK_AT) expected = TimeLockMerkleDropH07.NotYetUnlocked.selector;
        else if (block.timestamp >= EXPIRES_AT) expected = TimeLockMerkleDropH07.DropExpired.selector;
        else if (recordDigest[index] != 0) expected = TimeLockMerkleDropH07.AlreadyClaimed.selector;

        bytes memory data = abi.encodeCall(DROP.claim, (index, MerkleTreeLib.root(leaves), new bytes32[](0)));
        vm.prank(actors[actorSeed % actors.length]);
        (bool ok, bytes memory reason) = address(DROP).call(data);
        _judge("claimWithRoot", ok, reason, expected);
        if (!ok) ++refusedRootClaims;
    }

    function deposit(uint256 actorSeed, uint256 amount, bool forced) external {
        amount = bound(amount, 0, 1_000_000 ether);
        if (forced) {
            // As block rewards or a self-destructing sender would: no call to `receive`.
            vm.deal(address(DROP), address(DROP).balance + amount);
        } else {
            address actor = actors[actorSeed % actors.length];
            vm.deal(actor, amount);
            vm.prank(actor);
            (bool ok, bytes memory reason) = address(DROP).call{value: amount}("");
            _judge("deposit", ok, reason, bytes4(0));
        }
        ethIn += amount;
    }

    /// @dev Half of the sweeps come from the owner, so the paying path is reached often.
    function sweep(uint256 actorSeed, uint256 sinkSeed) external {
        address actor = actorSeed % 2 == 0 ? OWNER : actors[(actorSeed >> 1) % actors.length];
        address to = sinks[sinkSeed % sinks.length];
        uint256 held = address(DROP).balance;

        bytes4 expected;
        if (actor != OWNER) expected = TimeLockMerkleDropH07.NotOwner.selector;
        else if (block.timestamp < EXPIRES_AT) expected = TimeLockMerkleDropH07.NotExpired.selector;
        else if (to == address(0)) expected = TimeLockMerkleDropH07.ZeroAddress.selector;
        else if (to == REFUSER) expected = TimeLockMerkleDropH07.SweepFailed.selector;

        vm.prank(actor);
        (bool ok, bytes memory reason) = address(DROP).call(abi.encodeCall(DROP.sweepAfterExpiry, (payable(to))));
        _judge("sweep", ok, reason, expected);
        if (!ok) {
            ++refusedSweeps;
        } else if (to != address(DROP)) {
            ethOut += held;
            ++paidSweeps;
        }
    }

    function _judge(string memory what, bool ok, bytes memory reason, bytes4 expected) internal {
        if (ok != (expected == bytes4(0))) violation = string.concat(what, ok ? ": succeeded" : ": reverted");
        else if (!ok && bytes4(reason) != expected) violation = string.concat(what, ": wrong error");
    }
}

/// @notice Custody and record invariants under hostile recipients and bitmap edge indices.
contract TimeLockMerkleDropH07CustodyInvariantTest is DropFixture {
    CustodyHandler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new CustodyHandler(testDrop, LAUNCH_OWNER, leaves);
        vm.warp(UNLOCK_AT - 1 hours);

        bytes4[] memory selectors = new bytes4[](5);
        selectors[0] = handler.warp.selector;
        selectors[1] = handler.claim.selector;
        selectors[2] = handler.deposit.selector;
        selectors[3] = handler.sweep.selector;
        selectors[4] = handler.claimWithRoot.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
    }

    /// @dev What the drop holds is what came in less what the owner's sweeps paid out, every wei that
    /// left is with a recipient the owner named, and no caller ever ends up holding any of it.
    /// forge-config: default.invariant.runs = 256
    /// forge-config: default.invariant.depth = 64
    function invariant_EveryWeiIsAccountedFor() public view {
        _checkCustody();
    }

    /// @dev Each record is exactly what its one successful claim wrote, for as long as the run lasts.
    /// forge-config: default.invariant.runs = 256
    /// forge-config: default.invariant.depth = 64
    function invariant_RecordsAreWrittenOnceAndNeverChange() public view {
        _checkRecords();
    }

    function _checkCustody() internal view {
        assertEq(handler.violation(), "");
        assertEq(address(testDrop).balance + handler.ethOut(), handler.ethIn(), "ETH created or lost");
        assertEq(handler.sinkBalances(), handler.ethOut(), "ETH left for somewhere else");
        if (block.timestamp < EXPIRES_AT) assertEq(handler.ethOut(), 0, "ETH left before expiry");
        for (uint256 i; i < 3; ++i) {
            assertEq(handler.actorAt(i).balance, 0, "a caller was paid");
        }
        assertFalse(handler.HOSTILE().gotThrough(), "re-entered during a sweep");
    }

    function _checkRecords() internal view {
        assertEq(handler.violation(), "");
        uint256 claimed;
        for (uint256 i; i < handler.indexCount(); ++i) {
            uint256 index = handler.indexAt(i);
            bytes32 digest = handler.recordDigest(index);
            if (digest == 0) {
                _assertUnclaimed(testDrop, index);
                continue;
            }
            ++claimed;
            assertTrue(testDrop.isClaimed(index), "claim forgotten");
            (address claimant, bytes32 leaf, uint64 claimedAt) = testDrop.claimRecord(index);
            assertEq(keccak256(abi.encode(claimant, leaf, claimedAt)), digest, "record rewritten");
            assertTrue(claimedAt >= UNLOCK_AT && claimedAt < EXPIRES_AT, "claimed outside the window");
        }
        assertEq(claimed, handler.claims());
        // Never handed to `claim`: a neighbour in each used word, and the hostile sink's target.
        _assertUnclaimed(testDrop, 2);
        _assertUnclaimed(testDrop, 258);
        _assertUnclaimed(testDrop, 777);
    }

    /// @dev Shows the invariants are not vacuous: one sequence through the handler reaches every kind
    /// of outcome they are about.
    function test_HandlerReachesEveryOutcome() public {
        handler.claim(0, 0, 0, false); // too early
        handler.deposit(0, 1 ether, false);
        handler.sweep(0, 0); // too early
        handler.warp(0);
        assertEq(block.timestamp, UNLOCK_AT - 1);
        handler.warp(0);
        assertEq(block.timestamp, UNLOCK_AT);
        handler.claim(0, 0, 0, false);
        handler.claim(1, 0, 1, false); // duplicate
        handler.claim(1, 11, 1, true); // invalid
        handler.claimWithRoot(1, 11); // the root is not a leaf
        handler.claimWithRoot(1, 0); // nor on an index already taken
        assertEq(handler.refusedRootClaims(), 2);
        handler.claim(1, 11, 1, false);
        assertEq(handler.claims(), 2);
        assertEq(handler.refusedClaims(), 3);
        handler.warp(0);
        assertEq(block.timestamp, EXPIRES_AT - 1);
        handler.sweep(0, 0); // one second too early
        handler.warp(0);
        assertEq(block.timestamp, EXPIRES_AT);
        handler.claim(0, 1, 0, false); // too late
        handler.deposit(0, 2 ether, true);
        handler.sweep(1, 0); // not the owner
        handler.sweep(0, 3); // refused by the recipient
        handler.sweep(0, 5); // zero address
        handler.sweep(0, 4); // to the drop itself
        assertEq(handler.ethOut(), 0);
        handler.sweep(0, 2); // to the hostile sink
        assertEq(handler.HOSTILE().attempts(), 1);
        assertEq(handler.ethOut(), 3 ether);
        assertEq(handler.paidSweeps(), 1);
        assertEq(handler.refusedSweeps(), 5);
        _checkCustody();
        _checkRecords();
    }
}
