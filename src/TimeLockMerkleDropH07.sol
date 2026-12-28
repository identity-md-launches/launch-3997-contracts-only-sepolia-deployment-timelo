// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title TimeLockMerkleDropH07 (TLMD07)
/// @notice Hour 07 of 24 in the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
/// "Hour 07 - Night Parade: Scythe Stride 5 Wakes Every Mushroom Daemon".
///
/// A non-token, time-locked Merkle claim vault. A claim records, on chain, that `msg.sender` presented
/// a value that verifies against `MERKLE_ROOT` for a given index during the 24-hour window. It moves no
/// tokens and no ETH. The contract is not pausable, not upgradeable, mints nothing and charges no fees.
///
/// @dev Every parameter is a compile-time constant, so there is no constructor argument and nothing in
/// construction reads `block.timestamp`: the contract can be deployed before, during or after the window.
///
/// The only privileged action is `sweepAfterExpiry`, which lets `OWNER` move whatever native ETH the
/// contract happens to hold once the window has closed. `OWNER` is a constant: it is never `msg.sender`
/// of the deployment (a factory) and it cannot be transferred or renounced.
///
/// SECURITY NOTE, by design of the requested interface: the leaf is an opaque `bytes32` supplied by the
/// caller and checked with `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`. The contract does NOT bind the
/// leaf to `index` or to `msg.sender`, and it cannot tell a real leaf from an inner node of the tree.
/// `claim` refuses an empty proof, so the public root itself cannot be presented as a leaf
/// (`verifyLeaf(MERKLE_ROOT, [])` stays true, as `MerkleProof.verify` defines it). Anything that gives a
/// claim meaning off chain must check the recorded leaf against the published tree. See the README.
contract TimeLockMerkleDropH07 is ReentrancyGuard {
    /*//////////////////////////////////////////////////////////////
                                CONSTANTS
    //////////////////////////////////////////////////////////////*/

    /// @notice Which hour of the 24-hour series this drop is.
    uint8 public constant DROP_HOUR = 7;

    /// @notice First second at which claims are accepted: 2026-12-31T00:00:00Z.
    uint64 public constant UNLOCK_AT = 1_798_675_200;

    /// @notice First second at which claims are refused again: 2027-01-01T00:00:00Z.
    /// @dev Exactly `UNLOCK_AT + 86_400`, a 24-hour window that includes `UNLOCK_AT` and excludes `EXPIRES_AT`.
    uint64 public constant EXPIRES_AT = 1_798_761_600;

    /// @notice Root of the Merkle tree of claimable leaves (OpenZeppelin sorted-pair keccak256 tree).
    bytes32 public constant MERKLE_ROOT = 0x061ddb10b7a1203c5c58bf64c42ab1159e1bcb2a8964c4ed40f7a50105d4ace9;

    /// @notice The launch owner: the only account that may call `sweepAfterExpiry`.
    address public constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    string private constant SYMBOL = "TLMD07";

    /*//////////////////////////////////////////////////////////////
                                 STORAGE
    //////////////////////////////////////////////////////////////*/

    /// @dev `claimant` and `claimedAt` share one slot.
    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    /// @dev Packed claim bitmap: bit `index % 256` of word `index / 256` is set once `index` is claimed.
    mapping(uint256 wordIndex => uint256 word) private _claimedBitMap;

    mapping(uint256 index => ClaimRecord record) private _claimRecords;

    /*//////////////////////////////////////////////////////////////
                            EVENTS AND ERRORS
    //////////////////////////////////////////////////////////////*/

    /// @notice Emitted once per index, when it is claimed.
    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    /// @notice Emitted when the owner sweeps the native ETH balance after expiry.
    event SweptAfterExpiry(address indexed to, uint256 amount);

    /// @notice Emitted when native ETH is sent to the contract.
    event NativeReceived(address indexed from, uint256 amount);

    /// @notice `block.timestamp < UNLOCK_AT`.
    error NotYetUnlocked();
    /// @notice `block.timestamp >= EXPIRES_AT`.
    error DropExpired();
    /// @notice The index has already been claimed.
    error AlreadyClaimed();
    /// @notice `proof` is empty, or `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` is false.
    error InvalidProof();
    /// @notice The caller is not `OWNER`.
    error NotOwner();
    /// @notice `sweepAfterExpiry` was called while `block.timestamp < EXPIRES_AT`.
    error NotExpired();
    /// @notice The sweep recipient is the zero address.
    error ZeroAddress();
    /// @notice The sweep recipient refused the ETH.
    error SweepFailed();

    /*//////////////////////////////////////////////////////////////
                                  CLAIM
    //////////////////////////////////////////////////////////////*/

    /// @notice Records a claim of `index` by `msg.sender` during the window.
    /// @dev Checks run in this order: `NotYetUnlocked`, `DropExpired`, `AlreadyClaimed`, `InvalidProof`.
    /// There is no external call, so there is nothing to re-enter.
    /// @param index Position in the claim bitmap. Each index can be claimed once.
    /// @param leaf Value to prove against `MERKLE_ROOT`.
    /// @param proof Sibling hashes from `leaf` up to the root (sorted-pair hashing).
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();

        uint256 wordIndex = index >> 8;
        uint256 mask = 1 << (index & 0xff);
        uint256 word = _claimedBitMap[wordIndex];
        if (word & mask != 0) revert AlreadyClaimed();
        // An empty proof verifies exactly when `leaf == MERKLE_ROOT`, and the root is public, so it would
        // let any account claim any index while knowing no leaf. It is refused: a genuine leaf of a tree
        // with two or more leaves always has a non-empty proof.
        if (proof.length == 0 || !MerkleProof.verify(proof, MERKLE_ROOT, leaf)) revert InvalidProof();

        // In the window `block.timestamp < EXPIRES_AT < 2**64`, so the cast cannot truncate.
        uint64 claimedAt = uint64(block.timestamp);
        _claimedBitMap[wordIndex] = word | mask;
        _claimRecords[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});

        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /*//////////////////////////////////////////////////////////////
                               OWNER SWEEP
    //////////////////////////////////////////////////////////////*/

    /// @notice Sends the contract's whole native ETH balance to `to`. Owner only, and only once
    /// `block.timestamp >= EXPIRES_AT`.
    /// @dev A zero balance is swept as zero rather than refused, so the call is safe to repeat.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert NotExpired();
        if (to == address(0)) revert ZeroAddress();

        uint256 amount = address(this).balance;
        emit SweptAfterExpiry(to, amount);

        (bool sent,) = to.call{value: amount}("");
        if (!sent) revert SweepFailed();
    }

    /// @notice Accepts optional native ETH. Claims never pay it out: it can only leave through
    /// `sweepAfterExpiry`, to an address the owner chooses, after the window has closed.
    receive() external payable {
        emit NativeReceived(msg.sender, msg.value);
    }

    /*//////////////////////////////////////////////////////////////
                                  VIEWS
    //////////////////////////////////////////////////////////////*/

    /// @notice The owner, under the conventional name. Always `OWNER`.
    function owner() external pure returns (address) {
        return OWNER;
    }

    /// @notice Short identifier of this drop. This is not a token.
    function symbol() external pure returns (string memory) {
        return SYMBOL;
    }

    /// @notice Always zero: this contract mints nothing.
    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    /// @notice True from `UNLOCK_AT` (inclusive) to `EXPIRES_AT` (exclusive).
    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    /// @notice Whether `index` has been claimed.
    function isClaimed(uint256 index) public view returns (bool) {
        return _claimedBitMap[index >> 8] & (1 << (index & 0xff)) != 0;
    }

    /// @notice Who claimed `index`, with which leaf, and when. All zero while unclaimed.
    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _claimRecords[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`, independent of time and claim state.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) external pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }
}
