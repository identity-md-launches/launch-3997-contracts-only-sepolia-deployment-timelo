# Vendored dependencies

These are ordinary files copied from the upstream releases below, so the project builds with no
network and no git submodule. Nothing in them has been edited.

| Directory | Upstream | Release | Commit | Licence |
| --- | --- | --- | --- | --- |
| `forge-std/` | github.com/foundry-rs/forge-std | v1.18.0 | `429be6ed31a005436cf769b5919680a53d3cefac` | MIT or Apache-2.0 |
| `openzeppelin-contracts/` | github.com/OpenZeppelin/openzeppelin-contracts | v5.4.0 | `c64a1edb67b6e3f4a15cca8909c9482ad33a02b0` | MIT |

`forge-std/` holds the whole `src/` tree (tests only; none of it is deployed).

`openzeppelin-contracts/` holds only the three files the contract compiles against:

- `contracts/utils/ReentrancyGuard.sol`
- `contracts/utils/cryptography/MerkleProof.sol`
- `contracts/utils/cryptography/Hashes.sol` (imported by `MerkleProof.sol`)
