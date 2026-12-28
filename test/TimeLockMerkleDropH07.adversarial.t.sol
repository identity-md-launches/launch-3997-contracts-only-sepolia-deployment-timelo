// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH07} from "../src/TimeLockMerkleDropH07.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @dev Makes one prepared call back into the drop, and may return ETH, while being paid by a sweep.
contract CallbackRecipient {
    address internal target;
    bytes internal data;
    uint256 internal refund;

    bool public called;
    bool public innerOk;
    bytes4 public innerError;
    uint256 public dropBalanceSeen;

    function arm(address target_, bytes calldata data_, uint256 refund_) external {
        target = target_;
        data = data_;
        refund = refund_;
    }

    receive() external payable {
        called = true;
        dropBalanceSeen = target.balance;
        bytes memory reason;
        (innerOk, reason) = target.call{value: refund}(data);
        if (!innerOk) innerError = bytes4(reason);
    }
}

contract Refuser {
    receive() external payable {
        revert("refused");
    }
}

/// @dev Runs several calls in ONE transaction and keeps each result.
contract Batcher {
    function run(address target, bytes[] calldata calls) external returns (bool[] memory ok, bytes4[] memory errors) {
        ok = new bool[](calls.length);
        errors = new bytes4[](calls.length);
        for (uint256 i; i < calls.length; ++i) {
            bytes memory reason;
            (ok[i], reason) = target.call(calls[i]);
            if (!ok[i]) errors[i] = bytes4(reason);
        }
    }
}

/// @notice Inputs and callers the interface does not advertise: calls made mid-sweep, several calls in
/// one transaction, malformed calldata, odd trees, and the ABI as the brief spells it.
contract TimeLockMerkleDropH07AdversarialTest is DropFixture {
    address payable internal treasury = payable(makeAddr("treasury"));

    /*//////////////////////////////////////////////////////////////
                     THE ABI, AS THE BRIEF SPELLS IT
    //////////////////////////////////////////////////////////////*/

    // Written from literal signatures. Tests that use the contract's own declarations would follow it
    // if an event field stopped being indexed or an error were renamed.

    function test_DropClaimedHasTheBriefsTopicsAndData() public {
        vm.warp(UNLOCK_AT + 5);
        bytes32[] memory proof = proofFor(6);
        vm.recordLogs();
        vm.prank(alice);
        testDrop.claim(300, leaves[6], proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(logs.length, 1, "a claim emits exactly one event");
        assertEq(logs[0].emitter, address(testDrop));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(logs[0].topics[1], bytes32(uint256(7)));
        assertEq(logs[0].topics[2], bytes32(uint256(300)));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(alice))));
        assertEq(logs[0].data, abi.encode(leaves[6], UNLOCK_AT + 5));
    }

    function test_ClaimErrorsHaveTheBriefsNames() public {
        bytes memory claim =
            abi.encodeWithSignature("claim(uint256,bytes32,bytes32[])", uint256(1), leaves[1], proofFor(1));
        bytes memory wrong =
            abi.encodeWithSignature("claim(uint256,bytes32,bytes32[])", uint256(2), leaves[1], proofFor(2));

        vm.warp(UNLOCK_AT - 1);
        _expectError(claim, "NotYetUnlocked()");
        vm.warp(UNLOCK_AT);
        _expectError(wrong, "InvalidProof()");
        (bool ok,) = address(testDrop).call(claim);
        assertTrue(ok);
        _expectError(claim, "AlreadyClaimed()");
        vm.warp(EXPIRES_AT);
        _expectError(claim, "DropExpired()");
    }

    function _expectError(bytes memory data, string memory signature) internal {
        (bool ok, bytes memory reason) = address(testDrop).call(data);
        assertFalse(ok, signature);
        assertEq(reason, abi.encodeWithSelector(bytes4(keccak256(bytes(signature)))), signature);
    }

    function test_ViewsHaveTheBriefsSignaturesAndReturnShapes() public {
        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        testDrop.claim(1, leaves[1], proofFor(1));

        assertEq(_view(abi.encodeWithSignature("symbol()")), abi.encode("TLMD07"));
        assertEq(_view(abi.encodeWithSignature("totalSupply()")), abi.encode(uint256(0)));
        assertEq(_view(abi.encodeWithSignature("isWindowOpen()")), abi.encode(true));
        assertEq(_view(abi.encodeWithSignature("isClaimed(uint256)", 1)), abi.encode(true));
        assertEq(
            _view(abi.encodeWithSignature("claimRecord(uint256)", 1)), abi.encode(alice, leaves[1], uint64(UNLOCK_AT))
        );
        assertEq(
            _view(abi.encodeWithSignature("verifyLeaf(bytes32,bytes32[])", leaves[1], proofFor(1))), abi.encode(true)
        );
    }

    function _view(bytes memory data) internal view returns (bytes memory returned) {
        bool ok;
        (ok, returned) = address(testDrop).staticcall(data);
        assertTrue(ok, "view reverted");
    }

    /*//////////////////////////////////////////////////////////////
                           CALLS MADE MID-SWEEP
    //////////////////////////////////////////////////////////////*/

    function _sweepTo(address to) internal {
        vm.prank(LAUNCH_OWNER);
        testDrop.sweepAfterExpiry(payable(to));
    }

    function test_RecipientThatIsNotTheOwnerCannotSweepAgain() public {
        CallbackRecipient recipient = new CallbackRecipient();
        recipient.arm(address(testDrop), abi.encodeCall(testDrop.sweepAfterExpiry, (payable(recipient))), 0);
        _fund(address(testDrop), 4 ether);
        vm.warp(EXPIRES_AT);
        _sweepTo(address(recipient));

        assertTrue(recipient.called());
        assertFalse(recipient.innerOk(), "re-entered the sweep");
        assertEq(recipient.innerError(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(recipient.dropBalanceSeen(), 0);
        assertEq(address(recipient).balance, 4 ether);
    }

    function test_RecipientCannotClaimFromInsideTheSweep() public {
        CallbackRecipient recipient = new CallbackRecipient();
        recipient.arm(address(testDrop), abi.encodeCall(testDrop.claim, (2, leaves[2], proofFor(2))), 0);
        _fund(address(testDrop), 1 ether);
        vm.warp(EXPIRES_AT);
        _sweepTo(address(recipient));

        assertFalse(recipient.innerOk(), "claimed after expiry");
        assertEq(recipient.innerError(), TimeLockMerkleDropH07.DropExpired.selector);
        _assertUnclaimed(testDrop, 2);
    }

    function test_EthReturnedDuringASweepCanBeSweptAgain() public {
        CallbackRecipient recipient = new CallbackRecipient();
        recipient.arm(address(testDrop), "", 1 ether);
        _fund(address(testDrop), 4 ether);
        vm.warp(EXPIRES_AT);
        _sweepTo(address(recipient));

        assertTrue(recipient.innerOk());
        assertEq(address(testDrop).balance, 1 ether);
        assertEq(address(recipient).balance, 3 ether);

        _sweepTo(treasury);
        assertEq(treasury.balance, 1 ether);
        assertEq(address(testDrop).balance, 0);
    }

    function test_SweepToTheDropItselfLosesNothing() public {
        _fund(address(testDrop), 2 ether);
        vm.warp(EXPIRES_AT);
        _sweepTo(address(testDrop));
        assertEq(address(testDrop).balance, 2 ether);

        _sweepTo(treasury);
        assertEq(treasury.balance, 2 ether);
    }

    /*//////////////////////////////////////////////////////////////
                     SEVERAL CALLS IN ONE TRANSACTION
    //////////////////////////////////////////////////////////////*/

    /// @dev A refused sweep must release the guard for the rest of the same transaction.
    function test_FailedSweepDoesNotBlockTheNextOneInTheSameTransaction() public {
        vm.etch(LAUNCH_OWNER, address(new Batcher()).code);
        _fund(address(testDrop), 5 ether);
        vm.warp(EXPIRES_AT);

        bytes[] memory calls = new bytes[](4);
        calls[0] = abi.encodeCall(testDrop.sweepAfterExpiry, (payable(new Refuser())));
        calls[1] = abi.encodeCall(testDrop.sweepAfterExpiry, (payable(address(0))));
        calls[2] = abi.encodeCall(testDrop.sweepAfterExpiry, (treasury));
        calls[3] = abi.encodeCall(testDrop.sweepAfterExpiry, (treasury));
        (bool[] memory ok, bytes4[] memory errors) = Batcher(LAUNCH_OWNER).run(address(testDrop), calls);

        assertFalse(ok[0]);
        assertEq(errors[0], TimeLockMerkleDropH07.SweepFailed.selector);
        assertFalse(ok[1]);
        assertEq(errors[1], TimeLockMerkleDropH07.ZeroAddress.selector);
        assertTrue(ok[2]);
        assertTrue(ok[3], "guard stayed locked after a sweep");
        assertEq(treasury.balance, 5 ether);
    }

    /// @dev Also shows the claimant is the direct caller, not the account that started the transaction.
    function test_BatchedClaimsKeepDuplicateAndProofChecks() public {
        Batcher batcher = new Batcher();
        vm.warp(UNLOCK_AT);

        bytes[] memory calls = new bytes[](4);
        calls[0] = abi.encodeCall(testDrop.claim, (0, leaves[0], proofFor(0)));
        calls[1] = abi.encodeCall(testDrop.claim, (0, leaves[0], proofFor(0)));
        calls[2] = abi.encodeCall(testDrop.claim, (1, leaves[1], proofFor(2)));
        calls[3] = abi.encodeCall(testDrop.claim, (2, leaves[2], proofFor(2)));
        vm.prank(alice, alice);
        (bool[] memory ok, bytes4[] memory errors) = batcher.run(address(testDrop), calls);

        assertTrue(ok[0]);
        assertFalse(ok[1]);
        assertEq(errors[1], TimeLockMerkleDropH07.AlreadyClaimed.selector);
        assertFalse(ok[2]);
        assertEq(errors[2], TimeLockMerkleDropH07.InvalidProof.selector);
        assertTrue(ok[3]);

        _assertClaimed(testDrop, 0, address(batcher), leaves[0], UNLOCK_AT);
        _assertUnclaimed(testDrop, 1);
        _assertClaimed(testDrop, 2, address(batcher), leaves[2], UNLOCK_AT);
    }

    /*//////////////////////////////////////////////////////////////
                            MALFORMED CALLDATA
    //////////////////////////////////////////////////////////////*/

    /// @dev Every proper prefix of a valid claim is refused and records nothing.
    function test_TruncatedClaimCalldataReverts() public {
        vm.warp(UNLOCK_AT);
        bytes memory data = abi.encodeCall(testDrop.claim, (5, leaves[5], proofFor(5)));
        // From one byte up: no calldata at all is a plain ETH transfer, which `receive` accepts.
        for (uint256 length = 1; length < data.length; length += 7) {
            bytes memory cut = new bytes(length);
            for (uint256 i; i < length; ++i) {
                cut[i] = data[i];
            }
            (bool ok,) = address(testDrop).call(cut);
            assertFalse(ok, "truncated claim accepted");
        }
        _assertUnclaimed(testDrop, 5);
        (bool whole,) = address(testDrop).call(data);
        assertTrue(whole);
    }

    /// @dev A proof offset or length pointing outside the calldata cannot be read as a valid proof.
    function testFuzz_ProofPointingOutsideCalldataReverts(uint256 offset, uint256 length) public {
        vm.warp(UNLOCK_AT);
        bytes4 selector = testDrop.claim.selector;
        offset = bound(offset, 0x80, type(uint256).max);
        length = bound(length, 1, type(uint256).max);
        (bool ok,) = address(testDrop).call(abi.encodePacked(selector, abi.encode(uint256(5), testRoot, offset)));
        assertFalse(ok, "offset outside calldata accepted");
        (ok,) =
            address(testDrop).call(abi.encodePacked(selector, abi.encode(uint256(5), testRoot, uint256(0x60), length)));
        assertFalse(ok, "length outside calldata accepted");
        _assertUnclaimed(testDrop, 5);
    }

    /// @dev A recipient word with bits above the 160th is refused, not silently cut to an address.
    function testFuzz_SweepRefusesADirtyRecipientWord(uint256 word) public {
        word = bound(word, uint256(type(uint160).max) + 1, type(uint256).max);
        _fund(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.prank(LAUNCH_OWNER);
        (bool ok,) = address(drop).call(abi.encodePacked(drop.sweepAfterExpiry.selector, word));
        assertFalse(ok);
        assertEq(address(drop).balance, 1 ether);
    }

    /*//////////////////////////////////////////////////////////////
                          TREES OF OTHER SHAPES
    //////////////////////////////////////////////////////////////*/

    function _dropWithRoot(bytes32 root) internal returns (TimeLockMerkleDropH07 patched) {
        patched = new TimeLockMerkleDropH07();
        assertGt(_replaceRoot(address(patched), PRODUCTION_ROOT, root), 0);
    }

    /// forge-config: default.fuzz.runs = 256
    function testFuzz_ClaimWorksForAnyTreeSize(uint256 size, uint256 pick, uint256 index, bytes32 seed) public {
        size = bound(size, 2, 130);
        pick = bound(pick, 0, size - 1);
        bytes32[] memory tree = new bytes32[](size);
        for (uint256 i; i < size; ++i) {
            tree[i] = keccak256(abi.encode(seed, i));
        }
        TimeLockMerkleDropH07 other = _dropWithRoot(MerkleTreeLib.root(tree));
        bytes32[] memory proof = MerkleTreeLib.proof(tree, pick);

        vm.warp(EXPIRES_AT - 1);
        vm.prank(bob);
        other.claim(index, tree[pick], proof);
        _assertClaimed(other, index, bob, tree[pick], EXPIRES_AT - 1);
    }

    /// @dev `claim` refuses an empty proof, so one element is the shortest that must still work: both
    /// leaves of a two-leaf tree, and the lone last leaf of a three-leaf tree.
    function test_ClaimWorksWithAOneElementProof() public {
        bytes32[] memory two = new bytes32[](2);
        bytes32[] memory three = new bytes32[](3);
        for (uint256 i; i < 3; ++i) {
            if (i < 2) two[i] = leaves[i];
            three[i] = leaves[i];
        }
        TimeLockMerkleDropH07 pair = _dropWithRoot(MerkleTreeLib.root(two));
        TimeLockMerkleDropH07 odd = _dropWithRoot(MerkleTreeLib.root(three));
        vm.warp(UNLOCK_AT);

        _claimWithOneElement(pair, 0, leaves[0], leaves[1]);
        _claimWithOneElement(pair, 1, leaves[1], leaves[0]);
        _claimWithOneElement(odd, 2, leaves[2], MerkleTreeLib.hashPair(leaves[0], leaves[1]));
    }

    function _claimWithOneElement(TimeLockMerkleDropH07 target, uint256 index, bytes32 leaf, bytes32 sibling) internal {
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = sibling;
        vm.prank(alice);
        target.claim(index, leaf, proof);
        _assertClaimed(target, index, alice, leaf, UNLOCK_AT);
    }

    /// @dev Far deeper than any real tree, so no proof length is refused or cut short.
    function test_ClaimWorksWithAVeryDeepProof() public {
        bytes32[] memory proof = new bytes32[](300);
        bytes32 node = keccak256("deep leaf");
        for (uint256 i; i < proof.length; ++i) {
            proof[i] = keccak256(abi.encode("sibling", i));
            node = MerkleTreeLib.hashPair(node, proof[i]);
        }
        TimeLockMerkleDropH07 deep = _dropWithRoot(node);
        vm.warp(UNLOCK_AT);

        proof[299] ^= bytes32(uint256(1));
        vm.expectRevert(TimeLockMerkleDropH07.InvalidProof.selector);
        deep.claim(0, keccak256("deep leaf"), proof);

        proof[299] ^= bytes32(uint256(1));
        vm.prank(alice);
        deep.claim(0, keccak256("deep leaf"), proof);
        _assertClaimed(deep, 0, alice, keccak256("deep leaf"), UNLOCK_AT);
    }

    /*//////////////////////////////////////////////////////////////
                              PACKED BITMAP
    //////////////////////////////////////////////////////////////*/

    /// @dev The brief asks for a packed bitmap. Read from the storage slots each claim writes, with no
    /// assumption about the layout: claims in one 256-index word share a slot, others share none.
    function test_ClaimsShareAStorageWordPer256Indices() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory first = _slotsWritten(256);
        assertEq(_shared(first, _slotsWritten(257)), 1);
        assertEq(_shared(first, _slotsWritten(511)), 1);
        assertEq(_shared(first, _slotsWritten(255)), 0);
        assertEq(_shared(first, _slotsWritten(512)), 0);
    }

    function _slotsWritten(uint256 index) internal returns (bytes32[] memory writes) {
        bytes32[] memory proof = proofFor(0);
        vm.record();
        testDrop.claim(index, leaves[0], proof);
        (, writes) = vm.accesses(address(testDrop));
        assertGt(writes.length, 0);
    }

    function _shared(bytes32[] memory a, bytes32[] memory b) internal pure returns (uint256 count) {
        for (uint256 i; i < a.length; ++i) {
            for (uint256 j; j < b.length; ++j) {
                if (a[i] == b[j]) ++count;
            }
        }
    }
}
