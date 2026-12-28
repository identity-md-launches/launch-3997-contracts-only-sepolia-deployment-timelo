# TimeLockMerkleDropH07 (TLMD07)

Hour 07 of 24 in the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
**"Hour 07 — Night Parade: Scythe Stride 5 Wakes Every Mushroom Daemon"**.

One standalone contract, `src/TimeLockMerkleDropH07.sol`: a non-token, time-locked Merkle claim
vault. During a fixed 24-hour window, anyone who presents a value that verifies against the baked-in
Merkle root can record a claim against an index. A claim writes a record and emits an event. It moves
no tokens and no ETH.

- Not pausable, not upgradeable, no proxy, no `delegatecall`, no `selfdestruct`.
- Mints nothing: `totalSupply()` is always `0`. `symbol()` is a label, not a token ticker.
- No fees and no protocol token.
- One privileged action only: after expiry the owner may sweep whatever native ETH the contract holds.

## Deployment parameters

All of these are compile-time constants. The constructor takes **no arguments**, reads nothing from
the chain and cannot revert on `block.timestamp`, so the contract deploys identically before, during
or after the window.

| Constant | Value | Meaning |
| --- | --- | --- |
| `DROP_HOUR` | `7` | Hour of the series; first indexed topic of `DropClaimed` |
| `UNLOCK_AT` | `1798675200` | 2026-12-31T00:00:00Z, first second claims are accepted |
| `EXPIRES_AT` | `1798761600` | 2027-01-01T00:00:00Z, first second claims are refused again |
| window | `86400` s | `EXPIRES_AT - UNLOCK_AT`, exactly 24 hours |
| `MERKLE_ROOT` | `0x061ddb10b7a1203c5c58bf64c42ab1159e1bcb2a8964c4ed40f7a50105d4ace9` | Root the leaves are proven against |
| `OWNER` | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` | The launch owner; only caller of `sweepAfterExpiry` |
| `symbol()` | `"TLMD07"` | |
| `totalSupply()` | `0` | |

| Launch fact | Value |
| --- | --- |
| Chain | Sepolia, chain id `11155111` |
| Contract name | `TimeLockMerkleDropH07` (21 characters) |
| Constructor arguments | none |
| ETH sent at deployment | none (the constructor is not payable) |
| Runtime size | about 2.5 kB (limit 24,576) |
| Compiler | solc `0.8.26`, optimizer on, 200 runs, EVM `cancun`, `bytecode_hash = "none"` |

This repository contains no `launch.json` and no deployment script: the launch deploys the contract
from its built bytecode through the project factory, and nothing here signs or broadcasts.

### Compiler version

The brief asks for a Solidity 0.8.24 contract. The sources are `pragma solidity ^0.8.24` and build
and pass every test with exactly 0.8.24 (`forge test --use 0.8.24`). `foundry.toml` nevertheless pins
`solc = "0.8.26"`, because the launch's protected deployment tests are `pragma solidity 0.8.26`
exactly and do not compile in a project pinned to 0.8.24. If the bytecode must come from 0.8.24
itself, change that one line; nothing else depends on it.

## Interface

```solidity
function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external;
function sweepAfterExpiry(address payable to) external; // owner only, from EXPIRES_AT
receive() external payable;

function symbol() external pure returns (string memory);      // "TLMD07"
function totalSupply() external pure returns (uint256);       // 0
function owner() external pure returns (address);             // OWNER
function isWindowOpen() external view returns (bool);
function isClaimed(uint256 index) external view returns (bool);
function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt);
function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) external pure returns (bool);

event DropClaimed(uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt);
event SweptAfterExpiry(address indexed to, uint256 amount);
event NativeReceived(address indexed from, uint256 amount);
```

### `claim`

Checks run in this order, and the first that fails decides the error:

| Condition | Error |
| --- | --- |
| `block.timestamp < UNLOCK_AT` | `NotYetUnlocked()` |
| `block.timestamp >= EXPIRES_AT` | `DropExpired()` |
| `index` already claimed | `AlreadyClaimed()` |
| `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` is false | `InvalidProof()` |

On success it sets the index's bit in a packed bitmap (256 indices per storage word), stores
`claimant = msg.sender`, `leaf` and `claimedAt = uint64(block.timestamp)`, and emits `DropClaimed`.
A record is written once and can never change. `claim` makes no external call and accepts no ETH.

| Timestamp | `claim` | `isWindowOpen()` | `sweepAfterExpiry` (owner) |
| --- | --- | --- | --- |
| `UNLOCK_AT - 1` | `NotYetUnlocked` | false | `NotExpired` |
| `UNLOCK_AT` | accepted | true | `NotExpired` |
| `EXPIRES_AT - 1` | accepted | true | `NotExpired` |
| `EXPIRES_AT` | `DropExpired` | false | accepted |

`verifyLeaf` is the same Merkle check with no time or claim-state condition, for checking a proof
before or after the window. Proofs use OpenZeppelin's sorted-pair keccak256 hashing.

### `sweepAfterExpiry`

Sends the contract's whole native ETH balance to `to`. It reverts with `NotOwner()` for any caller
but `OWNER`, `NotExpired()` while `block.timestamp < EXPIRES_AT`, `ZeroAddress()` for a zero
recipient and `SweepFailed()` if the recipient refuses the ETH (the balance then stays put). It is
protected by OpenZeppelin's `ReentrancyGuard`. A zero balance is swept as zero rather than refused,
so the call can be repeated whenever ETH arrives later.

## Decisions the brief left to the build

| Decision | Choice | Why |
| --- | --- | --- |
| Where the owner comes from | The constant `OWNER`, the launch owner | The brief requires zero constructor arguments, and the deployer is a factory that must never own the contract |
| Ownership transfer | None: no transfer, no renounce | The brief allows no admin power beyond the sweep. The owner address cannot be changed, lost to a mistaken transfer, or set to zero |
| How ETH gets in | A plain `receive()` that emits `NativeReceived` | The brief describes an "optional native ETH balance"; without `receive` the sweep could only ever move force-sent ETH |
| Sweep of a zero balance | Succeeds, emits amount `0` | Removes a pointless failure mode; the call is idempotent |
| Extra errors | `NotOwner`, `NotExpired`, `ZeroAddress`, `SweepFailed` | The brief names only the four claim errors |

## Trust assumptions and owner powers

- The owner can do exactly one thing: after `EXPIRES_AT`, send the contract's ETH to an address of
  its choice. It cannot pause, change the root, the window or the records, claim on anyone's
  behalf, or touch anything before expiry.
- **ETH sent to this contract is a donation to the owner.** Claims never pay it out, senders cannot
  take it back, and it is locked until expiry. Do not send ETH here expecting claimants to receive it.
- If the owner key is lost, ETH in the contract is stuck forever. Claims are unaffected.
- The deployer (the launch factory) has no power at all, and neither does IMD.
- Validators can nudge `block.timestamp` by a few seconds. That can only shift the two boundary
  seconds slightly; no value depends on it.

## Known limitations

These follow from the requested interface, where the leaf is an opaque `bytes32` supplied by the
caller and checked only with `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`. They are pinned down by
the `test_Limitation_*` tests so nobody mistakes a claim record for more than it is.

1. **A leaf is not bound to an index or to a caller.** The contract cannot know how the requester's
   leaves are encoded, so it cannot check that `leaf` belongs to `index` or to `msg.sender`. Any
   account holding one valid `(leaf, proof)` can claim any unclaimed index with it, and can reuse it
   for as many indices as it likes. Sorted-pair hashing is commutative, so a holder's proof also
   reveals a sibling leaf with a valid proof.
2. **Proofs are public once used.** A pending `claim` reveals its leaf and proof, so someone else can
   submit the same proof first and take that index (front-running), or reuse it elsewhere. The
   displaced holder can still record the same leaf at another unclaimed index.
3. **Inner nodes verify as leaves.** `MerkleProof.verify` accepts any inner node of the tree with the
   matching shorter proof, once a proof that passes through it is public.

The root itself is **not** accepted: `claim` reverts `InvalidProof` on an empty proof, so the public
`MERKLE_ROOT` cannot be presented as its own leaf to occupy indices without knowing anything about
the tree (`verifyLeaf(MERKLE_ROOT, [])` still returns true, because it is exactly
`MerkleProof.verify`). **Assumption: the production tree has at least two leaves.** In a one-leaf
tree the only leaf is the root and its proof is empty, so that claim would be refused; the contract
is immutable, so the requester must confirm the leaf count before launch.

Because a claim transfers nothing, the consequence of 1-3 is limited to the contents of the claim
records and `DropClaimed` events. **An index can be taken by anyone holding any valid leaf, so
consumers must key on the validated leaf, never on the index, and must not treat "index is claimed"
as proof of entitlement.** They must check that the recorded `leaf` is a genuine leaf of the
published tree (not an inner node) and that, under the requester's encoding, it belongs to that
`index` and `claimant`, and ignore records that are not.
Closing 1-3 on chain needs the leaf encoding of the fixed root, which the brief does not give: for
example recomputing the leaf from `(index, msg.sender)` inside `claim` and reverting `InvalidProof`
when it differs. That is the requester's decision; if the leaves are bearer values by design,
front-running cannot be closed inside this interface and should be accepted explicitly.

## After launch

There is nothing to configure: no setter, no initialization call, no role to grant.

Operational responsibilities:

| Who | What |
| --- | --- |
| Requester | Before the window opens, check every published `(leaf, proof)` with `verifyLeaf` on the deployed contract. The root is immutable; a wrong root cannot be fixed, only redeployed |
| Requester | Publish the tree and the leaf encoding so claimants can build proofs and consumers can validate records (see "Known limitations") |
| Indexers / consumers | Filter `DropClaimed` by `dropHour = 7` and validate `leaf` against the published tree before trusting a record |
| Owner | After 2027-01-01T00:00:00Z, call `sweepAfterExpiry(to)` if the contract holds ETH. `to` must be able to receive ETH |
| Launch deployer | Explorer verification with the settings in `foundry.toml` (no constructor arguments) |

## Tests

```sh
forge build
forge test
forge fmt --check
```

70 tests in five suites, all independent of environment variables, test order and caller address.

| File | Covers |
| --- | --- |
| `test/TimeLockMerkleDropH07.t.sol` | Constants, views, `claim` at `UNLOCK_AT - 1`, `UNLOCK_AT`, `EXPIRES_AT - 1`, `EXPIRES_AT`; duplicates; error precedence; seven kinds of invalid proof; bitmap word boundaries; the documented limitations |
| `test/TimeLockMerkleDropH07.sweep.t.sol` | Sweep time gating at every boundary, owner-only access (deployer, claimant, stranger), zero and rejecting recipients, repeated sweeps, force-sent ETH, reentrancy through the owner's own address, `receive` |
| `test/TimeLockMerkleDropH07.deploy.t.sol` | CREATE2 deployment from bare creation code through a stand-in factory, owner is never the factory, constructor at any timestamp (fuzzed), non-payable constructor, the launch floor's size and opcode scan |
| `test/TimeLockMerkleDropH07.fuzz.t.sol` | Fuzzed timestamps, indices, callers, leaves and proofs; `verifyLeaf` against an independent Merkle implementation; bitmap isolation; sweep gating and conservation |
| `test/TimeLockMerkleDropH07.invariant.t.sol` | Random sequences of claims, deposits, sweeps and time jumps across the whole window, each call's outcome predicted from a ghost ledger; records immutable; ETH leaves only through an owner sweep after expiry |

### How valid claims are tested without the real leaves

The leaves behind the production root are the requester's and are not in this repository, so no
genuine multi-leaf proof against it can be built here. The tests use two instances:

- `drop` is the contract exactly as deployed. Against the production root it is tested for time
  gating, rejection of foreign proofs, and refusal of the root presented as its own leaf with an
  empty proof at every point of the window.
- `testDrop` is the **same deployed runtime bytecode** with the 32-byte root constant overwritten
  (`vm.etch`) by the root of an 11-leaf tree built in the test. A test checks byte by byte that
  nothing else differs. Valid, duplicate and tampered claims run against this instance.

### What the tests do not cover

- No real leaf or proof of the production tree has been checked against `MERKLE_ROOT`. That is the
  requester's pre-window check, listed above.
- No fork or live-network test: nothing here touches Sepolia.
- Slither and other static analysers were not run. A mutation check (22 hand-written changes to the
  contract's conditions, each expected to break a test) was run during development; all were caught.
- Passing tests are not an audit. The contract custodies no user funds, but any ETH sent to it is
  under the owner's control after expiry.

## Layout

```
foundry.toml                         compiler pin, remappings, fuzz and invariant settings
src/TimeLockMerkleDropH07.sol        the contract
test/                                the five suites above
test/utils/DropFixture.sol           shared setup, the test tree, the root-patched instance
test/utils/MerkleTreeLib.sol         independent reference Merkle tree (tests only)
lib/                                 vendored forge-std and OpenZeppelin files, see lib/README.md
```
