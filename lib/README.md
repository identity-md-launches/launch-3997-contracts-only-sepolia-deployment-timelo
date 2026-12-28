# Vendored dependencies

These are ordinary files copied from the upstream releases below, so the project builds with no
network and no git submodule. No code in them has been edited. One file differs from upstream in
whitespace only: `openzeppelin-contracts/contracts/utils/cryptography/MerkleProof.sol` was re-wrapped
by `forge fmt` in the multiproof function signatures and two ternaries (code the drop never calls);
with all whitespace removed it is identical to the v5.4.0 file. `ReentrancyGuard.sol` and `Hashes.sol`
are byte-identical to upstream.

| Directory | Upstream | Release | Commit | Licence |
| --- | --- | --- | --- | --- |
| `forge-std/` | github.com/foundry-rs/forge-std | v1.18.0 | `429be6ed31a005436cf769b5919680a53d3cefac` | MIT or Apache-2.0 |
| `openzeppelin-contracts/` | github.com/OpenZeppelin/openzeppelin-contracts | v5.4.0 | `c64a1edb67b6e3f4a15cca8909c9482ad33a02b0` | MIT |

`forge-std/` holds the whole `src/` tree (tests only; none of it is deployed).

`openzeppelin-contracts/` holds only the three files the contract compiles against:

- `contracts/utils/ReentrancyGuard.sol`
- `contracts/utils/cryptography/MerkleProof.sol`
- `contracts/utils/cryptography/Hashes.sol` (imported by `MerkleProof.sol`)
