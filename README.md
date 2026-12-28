# TimeLockMerkleDropH15 (TLMD15)

Hour 15 of 24 of the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
"Hour 15 — Thirty Binary Slots for Twenty-Six Morse Letters".

`TimeLockMerkleDropH15` is a non-token, time-locked Merkle claim vault for Sepolia. During one fixed
24-hour window, anyone who presents a leaf that proves against the baked-in Merkle root can claim an index.
A claim moves no value: it records who claimed the index, with which leaf and when, and emits `DropClaimed`.

The contract is a single standalone contract with no constructor arguments. It is not pausable, not
upgradeable, mints no token, charges no fee and has one privileged function: after the drop has expired, the
owner may sweep any native ETH that was optionally sent to it.

## Deployment parameters

All of them are compile-time constants in `src/TimeLockMerkleDropH15.sol`. Nothing is configurable at or
after deployment.

| Constant | Value | Meaning |
| --- | --- | --- |
| `DROP_HOUR` | `15` | Which hourly drop this is |
| `UNLOCK_AT` | `1798704000` | 2026-12-31T08:00:00Z, first second claims are accepted |
| `EXPIRES_AT` | `1798790400` | 2027-01-01T08:00:00Z, first second claims are refused again (`UNLOCK_AT + 86400`) |
| `MERKLE_ROOT` | `0x2480f0db2c27316ba2779093adaf1c2b8e693f75b4a95f2af80003274d6525a2` | Root of the claim tree |
| `OWNER` | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` | The launch's owner; the only account that may sweep |

| Launch fact | Value |
| --- | --- |
| Chain | Sepolia, chain id 11155111 |
| Contract name | `TimeLockMerkleDropH15` |
| Constructor arguments | none |
| ETH sent at deployment | none (the constructor is not payable) |
| `symbol()` / `name()` / `totalSupply()` | `"TLMD15"` / `"TimeLockMerkleDropH15"` / `0` |

The constructor reads no chain state. It cannot revert on `block.timestamp`, on the chain id or on who
deploys it, and the contract behaves the same whether it is deployed before, during or after the window
(`test/LaunchRehearsal.t.sol`). Deployed after `EXPIRES_AT` it can never accept a claim.

## Interface

### Claiming

`claim(uint256 index, bytes32 leaf, bytes32[] proof)` checks, in this order:

1. `block.timestamp < UNLOCK_AT` → `NotYetUnlocked()`
2. `block.timestamp >= EXPIRES_AT` → `DropExpired()`
3. `index` already claimed → `AlreadyClaimed()`
4. `leaf` does not prove against `MERKLE_ROOT` with `proof` → `InvalidProof()`

It then sets the index's bit in a packed bitmap (256 indices per storage word), stores
`(msg.sender, leaf, uint64(block.timestamp))`, and emits

```solidity
event DropClaimed(
    uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
);
```

`claim` makes no external call, is not payable and pays nothing out.

### Views

| Function | Returns |
| --- | --- |
| `symbol()` | `"TLMD15"` |
| `name()` | `"TimeLockMerkleDropH15"` |
| `totalSupply()` | `0`, always |
| `isWindowOpen()` | `block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT` |
| `isClaimed(uint256 index)` | whether the index was claimed |
| `claimRecord(uint256 index)` | `(address claimant, bytes32 leaf, uint64 claimedAt)`, all zero while unclaimed |
| `verifyLeaf(bytes32 leaf, bytes32[] proof)` | whether `claim` would accept this leaf and proof (see below) |
| `claimedBitMapWord(uint256 wordIndex)` | one raw bitmap word: bit `i` is index `wordIndex * 256 + i` |
| `owner()` / `OWNER()` | the sweep owner |
| `DROP_HOUR()`, `UNLOCK_AT()`, `EXPIRES_AT()`, `MERKLE_ROOT()` | the constants |

### ETH and the post-expiry sweep

- `receive()` accepts native ETH from anyone at any time and emits `EthReceived(from, amount)`. Sending ETH
  is optional and has no effect on claims.
- `sweepAfterExpiry(address payable to)` sends the whole ETH balance to `to` and emits `EthSwept(to, amount)`.
  It reverts with `NotOwner()` unless the caller is `OWNER`, with `NotYetExpired()` while
  `block.timestamp < EXPIRES_AT`, with `ZeroAddress()` for `to == address(0)` and with `SweepFailed()` if the
  recipient refuses the ETH (the balance then stays in place for another attempt). It is protected by
  OpenZeppelin's `ReentrancyGuard`. It may be called again for ETH that arrives later. With a zero balance it
  succeeds as a zero-value transfer.

## Assumptions and decisions

These are the points where the brief left room or where the implementation is stricter than its wording.
Each is covered by a test.

1. **The proof check is OpenZeppelin's, with nothing added.** `verifyLeaf(leaf, proof)` returns
   `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` and `claim` reverts `InvalidProof()` exactly when that is
   false. With an empty proof OpenZeppelin's check is `leaf == MERKLE_ROOT`. So a tree with a single leaf
   (root equal to that leaf) is claimable with the empty proof, and any client that predicts acceptance with
   OpenZeppelin alone gets the contract's answer. The other side of the same rule is listed under "Limits of
   the design": the root of a larger tree is accepted as a `leaf` too. Nothing in this repository establishes
   how many leaves the Hour 15 tree has; the contract works for one leaf as for many.
2. **The owner is a constant.** The brief requires zero constructor arguments, so the launch's owner
   (`0x293a101C65A367263141E0F354f1c6fCD190CEf3`) is baked in rather than passed in or taken from
   `msg.sender` (which would be the launch factory). Ownership cannot be transferred or renounced. The
   address is the owner the launch's terms give for this deployment; the brief itself names none. Because
   it is not a constructor argument, the launch manifest's `$owner` substitution does not apply to it, so
   the owner should compare `OWNER()` with their own wallet before sending ETH to the vault: only that
   address can ever sweep.
3. **ETH can be deposited.** The brief speaks of an optional native ETH balance, so the contract has a
   `receive()` function. There is no fallback and no other payable function.
4. **Leaves arrive already hashed.** The contract takes `bytes32 leaf` as given, as the brief specifies, and
   does not know how a leaf was derived. The tree must use OpenZeppelin's sorted-pair keccak256 node hashing
   (what `MerkleProof.verify` and `@openzeppelin/merkle-tree` use).
5. **Compiler.** The source is `pragma solidity ^0.8.24` and compiles unchanged with solc 0.8.24
   (`forge build --use 0.8.24`). `foundry.toml` pins solc 0.8.26, the version the launch pipeline builds and
   checks with, so the deployed bytecode is the 0.8.26 build with `evm_version = "cancun"`, optimizer on
   (200 runs) and `bytecode_hash = "none"`.
6. **Additions beyond the brief's list:** the views `name()`, `owner()`, `OWNER()` and
   `claimedBitMapWord()`, the events `EthReceived` and `EthSwept`, and the sweep errors `NotOwner`,
   `NotYetExpired`, `ZeroAddress` and `SweepFailed`.

## Limits of the design to know about

These follow from the requested interface and are not changed here.

- **A leaf is not tied to an index or to an account.** One valid `(leaf, proof)` can be used for any number
  of unclaimed indices, by any caller. Once a proof has appeared in a transaction (or in the mempool), anyone
  can copy it, including to claim the same index first. Whoever consumes `DropClaimed` decides what a claim
  means, and must check `index`, `claimant` and `leaf` against the published tree rather than treat every
  event as a win. `test_Documented_LeafIsNotBoundToIndexOrCaller` shows the behaviour.
- **Inner nodes prove like leaves.** Any inner node of the tree verifies against the root with a shorter
  proof, and inner nodes become public with the first published proof. Consumers must compare the event's
  `leaf` with the genuine leaf set. `test_Documented_InnerNodeProvesLikeALeaf` shows the behaviour.
- **The root proves like a leaf, with an empty proof.** `MERKLE_ROOT` is public, and
  `claim(index, MERKLE_ROOT, [])` is accepted for any unclaimed index from `UNLOCK_AT` on, by anyone, without
  knowing a leaf. This is OpenZeppelin's `MerkleProof.verify`, which the brief prescribes, and it is what
  makes a one-leaf tree claimable. For a tree with two or more leaves such a claim is not a genuine one: it
  shows in `DropClaimed` and `claimRecord` with `leaf == MERKLE_ROOT`, and it occupies the index for good.
  `test_Documented_RootClaimsAnyIndexWithoutALeaf` shows the behaviour.
- **A claim is not proof of knowledge.** Taken together: `DropClaimed` shows that someone presented bytes
  that verify, not that the claimant knew a leaf, and nothing on chain reserves an index for anyone. Closing
  this needs leaves that commit to the index and/or the claimant, recomputed inside `claim`, which depends on
  the leaf encoding behind the fixed root and is the requester's decision; it is not done here.
- **Indices are unbounded.** Any `uint256` index can be claimed once; the contract does not know how many
  slots the drop has.
- **Time is `block.timestamp`.** A block proposer can shift it by a few seconds. A claim is accepted in the
  first block whose timestamp is at least `UNLOCK_AT` and refused from the first block whose timestamp is at
  least `EXPIRES_AT`.
- **Only ETH can be recovered.** ERC-20 or NFT transfers to the contract cannot be withdrawn.

## Privileges and trust

| Who | Can do | Cannot do |
| --- | --- | --- |
| `OWNER` | After `EXPIRES_AT`: send the contract's ETH balance to an address of their choice | Claim on anyone's behalf, change the root, the window or any record, pause, upgrade, move ETH before expiry |
| Anyone | Claim an unclaimed index with a valid leaf and proof inside the window; send ETH; read the views | Anything else |
| Deployer / factory | Nothing | Nothing |

ETH sent to the contract is held until `EXPIRES_AT` and then goes wherever the owner sends it. Nobody,
including the sender, can get it back earlier. If the owner key is lost, that ETH is locked for good; if it
is compromised, the attacker can take that ETH after expiry. Claim records are unaffected in both cases.

## Operational responsibilities

After launch there is nothing to configure: the contract has no setter.

- **Requester, before launch:** confirm that `MERKLE_ROOT` is the root of the intended tree, that the tree
  has at least two leaves and uses sorted-pair keccak256 hashing. The root cannot be corrected after
  deployment; a wrong root means deploying a new contract.
- **Requester, off chain:** publish or distribute the leaves and proofs. The contract stores neither.
  Tell claimants which index goes with which leaf, if that matters to the drop.
- **Whoever reads the results:** validate `DropClaimed` events as described under "Limits".
- **Owner (`0x293a101C65A367263141E0F354f1c6fCD190CEf3`):** if ETH was sent to the contract, call
  `sweepAfterExpiry(to)` at or after 2027-01-01T08:00:00Z. Use a recipient that can receive ETH.
- **Launch operator (IdentityMD):** deploys the contract from the built bytecode and verifies it on the
  explorer with the settings in `foundry.toml`. No transaction is sent, and no key is used, by this
  repository. Launch at or before 2026-12-31T08:00:00Z to give claimants the whole window.

## Repository layout

| Path | Content |
| --- | --- |
| `src/TimeLockMerkleDropH15.sol` | The contract |
| `script/Deploy.s.sol` | Reference deployment for local rehearsal; reads no environment variable |
| `test/TimeLockMerkleDropH15.t.sol` | Claim path and views: unit, fuzz and `vm.warp` tests |
| `test/TimeLockMerkleDropH15.Sweep.t.sol` | ETH deposits and `sweepAfterExpiry`: gating, failure, reentrancy |
| `test/TimeLockMerkleDropH15.invariant.t.sol` | Stateful invariants over random call sequences |
| `test/LaunchRehearsal.t.sol` | CREATE2 deployment at any time, runtime size and opcode scan, owner |
| `test/utils/` | Fixture and a test-only Merkle tree builder |
| `lib/forge-std` | forge-std v1.11.0, vendored as plain files |
| `lib/openzeppelin-contracts` | OpenZeppelin Contracts v5.4.0 (npm package sources), vendored as plain files |

## Building and testing

```sh
forge build
forge test
forge fmt --check
```

No network, environment variable, `ffi` or file access is needed. The suite has 53 unit and fuzz tests and 4 stateful invariants.

How the tests reach a valid claim: only the requester knows the leaves behind the production root, so no test
can prove against it. The fixture (`test/utils/DropFixture.sol`) therefore deploys the real contract twice.
One instance is left untouched and used for everything that needs no valid proof (constants, window, bad
proofs, the whole sweep path). In the other, the 32-byte root constant in the deployed runtime code is
replaced with the root of a 30-leaf test tree using `vm.etch`; a test asserts that nothing but that constant
differs. Valid claims therefore run on production bytecode.

What the brief asked the tests to prove, and where:

| Requirement | Test |
| --- | --- |
| Revert at `UNLOCK_AT - 1` | `test_Claim_RevertsOneSecondBeforeUnlock`, `testFuzz_Claim_RevertsBeforeUnlock` |
| Valid claim at `UNLOCK_AT` | `test_Claim_SucceedsExactlyAtUnlock` |
| Valid claim at `EXPIRES_AT - 1` | `test_Claim_SucceedsOneSecondBeforeExpiry`, `testFuzz_Claim_SucceedsAnywhereInWindow` |
| Duplicate claim reverts | `test_Claim_RevertsOnDuplicate`, `testFuzz_Claim_DuplicateAlwaysReverts` |
| Revert at `EXPIRES_AT` | `test_Claim_RevertsExactlyAtExpiry`, `testFuzz_Claim_RevertsFromExpiryOn` |
| `sweepAfterExpiry` gating | `test_Sweep_OwnerRevertsUntilExpiry`, `test_Sweep_OwnerSucceedsExactlyAtExpiry`, `test_Sweep_RevertsForNonOwner_BeforeAndAfterExpiry`, `testFuzz_Sweep_*` |
| Reentrancy guard | `test_Sweep_ReentryIsBlockedByTheGuard`, `test_Sweep_ReentryThatBubblesUpFailsTheWholeSweep` |
| Invalid proofs | `test_Claim_RevertsOnInvalidProof`, `testFuzz_Claim_TamperedProofReverts`, `testFuzz_Claim_ArbitraryProofFailsAgainstProductionRoot` |
| Proof check equals OpenZeppelin's, empty proof included | `test_Claim_EmptyProofIsOpenZeppelinsRootEqualsLeaf`, `test_Claim_OneLeafTreeIsClaimableWithTheEmptyProof`, `testFuzz_VerifyLeaf_IsOpenZeppelinVerify`, `testFuzz_VerifyLeaf_EmptyProofAcceptsOnlyTheRoot`, `testFuzz_VerifyLeaf_MatchesOpenZeppelinOnRealAndTruncatedProofs` |
| Constructor never reverts on the clock | `test_Deploy_NeverRevertsOnTheClock`, `testFuzz_Deploy_AtAnyTimeOnAnyChainByAnyone` |

Not covered: a valid claim against the production root itself (its leaves are not available here), and
behaviour on a live Sepolia node (no fork tests, since the suite runs offline).

## Security status

The tests passing is not an audit. This contract holds no claimable value, but it may hold ETH for the owner
and its records may be relied on off chain, so an independent adversarial review before release is
recommended. Checks run for this delivery: `forge build` (with forge's built-in linter), `forge test` and
`forge fmt --check`. Slither and Mythril were not run. The linter's remaining notes are the uses of
`block.timestamp`, which are the purpose of a time lock; the ETH transfer in `sweepAfterExpiry`, which is
owner-only and behind the reentrancy guard; and the `DropClaimed` event in `claim`, which makes no external
call (the Merkle check is an inlined library function).
