// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH07} from "../../src/TimeLockMerkleDropH07.sol";
import {MerkleTreeLib} from "./MerkleTreeLib.sol";

/// @notice Shared setup for the drop's tests.
///
/// The leaves behind the production `MERKLE_ROOT` are the requester's and are not in this repository,
/// so no genuine multi-leaf proof can be built against it here. The tests therefore use two instances:
///
/// - `drop`: the contract exactly as it is deployed, with the production root.
/// - `testDrop`: the SAME deployed runtime bytecode, in which the 32-byte `MERKLE_ROOT` constant (the
///   operand of a PUSH32) is overwritten with the root of an 11-leaf tree built here. Nothing else
///   differs, which `test_TestDropIsProductionBytecodeWithOnlyTheRootReplaced` checks byte by byte.
abstract contract DropFixture is Test {
    // The brief's values, restated here so the contract's constants are checked against a second copy.
    uint8 internal constant DROP_HOUR = 7;
    uint256 internal constant UNLOCK_AT = 1_798_675_200; // 2026-12-31T00:00:00Z
    uint256 internal constant EXPIRES_AT = 1_798_761_600; // 2027-01-01T00:00:00Z
    bytes32 internal constant PRODUCTION_ROOT = 0x061ddb10b7a1203c5c58bf64c42ab1159e1bcb2a8964c4ed40f7a50105d4ace9;
    address internal constant LAUNCH_OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    uint256 internal constant LEAF_COUNT = 11;

    TimeLockMerkleDropH07 internal drop;
    TimeLockMerkleDropH07 internal testDrop;

    bytes32[] internal leaves;
    bytes32 internal testRoot;
    uint256 internal rootOccurrences;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal stranger = makeAddr("stranger");

    function setUp() public virtual {
        drop = new TimeLockMerkleDropH07();
        testDrop = new TimeLockMerkleDropH07();

        for (uint256 i; i < LEAF_COUNT; ++i) {
            leaves.push(leafFor(i));
        }
        testRoot = MerkleTreeLib.root(leaves);
        rootOccurrences = _replaceRoot(address(testDrop), PRODUCTION_ROOT, testRoot);
        require(rootOccurrences > 0, "root constant not found in runtime");
        require(testDrop.MERKLE_ROOT() == testRoot, "root not replaced");
    }

    /// @dev The test tree's leaf encoding (OpenZeppelin's double-hashed standard leaf). The contract
    /// itself treats a leaf as an opaque bytes32 and knows nothing of this encoding.
    function leafFor(uint256 i) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(i, recipientFor(i)))));
    }

    function recipientFor(uint256 i) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encode("recipient", i)))));
    }

    function proofFor(uint256 i) internal view returns (bytes32[] memory) {
        return MerkleTreeLib.proof(leaves, i);
    }

    function _noProof() internal pure returns (bytes32[] memory) {
        return new bytes32[](0);
    }

    function _fund(address target, uint256 amount) internal {
        address funder = makeAddr("funder");
        vm.deal(funder, amount);
        vm.prank(funder);
        (bool sent,) = target.call{value: amount}("");
        require(sent, "funding failed");
    }

    function _assertUnclaimed(TimeLockMerkleDropH07 target, uint256 index) internal view {
        assertFalse(target.isClaimed(index), "index is claimed");
        (address claimant, bytes32 leaf, uint64 claimedAt) = target.claimRecord(index);
        assertEq(claimant, address(0), "claimant set");
        assertEq(leaf, bytes32(0), "leaf set");
        assertEq(claimedAt, 0, "claimedAt set");
    }

    function _assertClaimed(
        TimeLockMerkleDropH07 target,
        uint256 index,
        address expectedClaimant,
        bytes32 expectedLeaf,
        uint256 expectedAt
    ) internal view {
        assertTrue(target.isClaimed(index), "index is not claimed");
        (address claimant, bytes32 leaf, uint64 claimedAt) = target.claimRecord(index);
        assertEq(claimant, expectedClaimant, "claimant");
        assertEq(leaf, expectedLeaf, "leaf");
        assertEq(claimedAt, expectedAt, "claimedAt");
    }

    /// @dev Overwrites every PUSH32 operand equal to `from` in `target`'s runtime code with `to`.
    function _replaceRoot(address target, bytes32 from, bytes32 to) internal returns (uint256 replaced) {
        bytes memory code = target.code;
        uint256 length = code.length;
        for (uint256 i = 1; i + 32 <= length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word == from && uint8(code[i - 1]) == 0x7f) {
                assembly ("memory-safe") {
                    mstore(add(add(code, 32), i), to)
                }
                ++replaced;
                i += 31;
            }
        }
        vm.etch(target, code);
    }
}
