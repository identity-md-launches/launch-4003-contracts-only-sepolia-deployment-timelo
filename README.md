# TimeLockMerkleDropH13

Hour 13 of 24 in the cee.wtf Secret Santa (#simsanta) drop — **Non-Latin Collations: Hangul, Tibetan, Burmese Above ASCII**.

The vault records the first accepted submission per index. Claims cost only network gas and distribute no assets. The metadata getters return `TLMD13` and a total supply of zero. There is no token, fee, pause switch, proxy, upgrade path or root setter.

## What a claim proves

A claim is accepted only with a **nonempty** proof for which `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` holds. OpenZeppelin returns the input unchanged for an empty proof, so `verifyLeaf(MERKLE_ROOT, [])` is true, as that library call always is. `claim()` does not accept it: the root is a public constant and presenting it shows no knowledge of the tree. Every `claim(index, leaf, [])` reverts with `InvalidProof`, for any caller, the owner included.

**Assumption to confirm before launch: the campaign tree has at least two leaves.** Only the root was supplied. In a one-leaf tree the leaf is the root and its proof is empty, so this vault would accept no claim at all. Such a tree would not gate anything either, because its only credential is the published root. The root cannot be changed after deployment.

The contract checks the supplied `bytes32` directly and never derives the leaf from the caller or the index. These limits follow from the requested `claim(index, leaf, proof)` interface and remain:

- A `(leaf, proof)` pair that has appeared in a transaction is accepted again at any other unused index, from any address.
- A node inside the tree is accepted as a leaf with the rest of its path. Each proof reveals such nodes.
- A pending claim can be copied and mined first. The copier is recorded as the claimant. The holder can still claim at another unused index with the same proof.

Binding a claim to its index and sender needs the tree's leaf encoding, which only the organizer has. A list of spent leaves without that binding would let a front-runner use up a holder's only leaf, so the vault keeps none.

Treat a record as evidence of who first submitted a verifying hash at that index. Never use it alone to authorize a reward or establish a participant's identity. The organizer should publish the intended index mapping, leaf encoding and sorted-pair proofs, and independently validate eligibility for any off-chain use.

## Sepolia launch

| Parameter | Value |
| --- | --- |
| Chain | Sepolia, 11155111 |
| Application | `src/TimeLockMerkleDropH13.sol:TimeLockMerkleDropH13` |
| Constructor | No arguments, 0 wei, no initialization call |
| Fixed owner | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |
| `DROP_HOUR` | 13 |
| `UNLOCK_AT` | 1798696800 · 2026-12-31 06:00:00 UTC, inclusive |
| `EXPIRES_AT` | 1798783200 · 2027-01-01 06:00:00 UTC, exclusive |
| `MERKLE_ROOT` | `0x5c1348f608ad4e65975bf3470277207c7f2d3b34fb323c57e49546129732a259` |

The launch service deploys this one contract through its factory. The supplied owner is fixed in the code and independent of the deployer. Deploy before unlock to provide all 86,400 seconds. Construction works at any timestamp, including after expiry. Delayed deployment never shifts or reopens the window.

The source targets Solidity `^0.8.24`. The `solc_0_8_24` profile pins 0.8.24. The default launch build pins 0.8.26 to compile the protected tests with their exact pragma. Both target Shanghai with 200 optimizer runs, the Yul optimizer disabled and no appended metadata. Both builds produce the same ABI and 2,529-byte runtime. Their creation bytecode differs, so the launch service must use the **same default build** for CREATE2 address prediction and deployment.

| Local build check | Keccak-256 |
| --- | --- |
| Default creation code, 2,561 bytes | `0x6e1422bff696676c530a9e43edd7601e5975bbbe6d91c49bc95998b8d68eca8c` |
| Deployed runtime, both profiles | `0xe44ffe22d96c9e7414e0ac73165e221b5aeb4969d086d79206ffad103bf12e9d` |

## After launch

- Before launch the organizer confirms that the tree behind `MERKLE_ROOT` has at least two leaves, so every genuine proof has at least one node.
- The launch service should verify the source, runtime, owner and constants on Sepolia before publishing the confirmed address. No configuration transactions or library deployments are needed.
- Participants can call `verifyLeaf(leaf, proof)` at any time. Check `isWindowOpen()` and `isClaimed(index)`, then submit `claim(index, leaf, proof)` with a nonempty proof and zero ETH. The inclusion block's timestamp determines eligibility. The checks run in order and revert with `NotYetUnlocked`, `DropExpired`, `AlreadyClaimed` or `InvalidProof`.
- Indexers can follow `DropClaimed` by hour, index and claimant. Each successful submission sets one bit in a 256-index word. `claimRecord(index)` returns the sender, leaf and Unix time in seconds, or all zeroes for an unused index. Records persist after expiry.
- Plain ETH transfers are optional and create no refund rights. The fixed owner must retain access and check the destination before calling `sweepAfterExpiry(to)` at or after expiry. This is the only privileged action. It sends the entire balance to a nonzero recipient other than the vault. An empty balance is a no-op. A failed transfer reverts, leaving the funds available for retry. A successful transfer emits `Swept`. Later deposits can be swept again. Ownership cannot be transferred and there is no token recovery function.

## Local checks

OpenZeppelin Contracts 5.4.0 (`MerkleProof`, `Hashes`, `BitMaps`, `ReentrancyGuard`) and forge-std 1.9.7 sources and licenses are vendored under `lib/`. With Foundry and the selected compiler installed, no network, RPC, keys or installation step is needed.

```sh
forge fmt --check
forge build --offline --sizes --disallow-linked-libraries
FOUNDRY_FUZZ_SEED=0x99a9f459b330da8fd05803d6ee1ce00a70b3a6a370085f5509e4aece0d7e6a02 forge test --offline --fuzz-runs 10000
FOUNDRY_FUZZ_SEED=0x99a9f459b330da8fd05803d6ee1ce00a70b3a6a370085f5509e4aece0d7e6a02 forge test --offline --profile solc_0_8_24 --fuzz-runs 10000
```

The tests cover CREATE2 at arbitrary timestamps, both sides of each time boundary, event fields, error priority, proof handling, independent bitmap entries, ETH conservation, rejecting recipients and an authorized reentrant callback.

No campaign leaf or proof was supplied, and the pinned root can no longer be claimed with an empty proof. The success paths therefore run on a second vault: the compiled runtime with its two copies of the 32-byte root replaced, through `vm.etch`, by the root of a four-leaf sorted-pair tree built in the test. One test restores the root and compares the result with the unmodified runtime hash, so nothing else differs. The unmodified vault is used for the configuration, the time gates, the sweep and every rejection, including `claim(index, MERKLE_ROOT, [])` over fuzzed callers, indices and times. No genuine campaign proof has been exercised end to end.

Forge flags the timestamp comparisons, narrowing cast and possible reentrancy. The window uses block time by design, and the expiry check bounds the value before conversion to `uint64`. Claim verification and bitmap updates use internal library calls. The sole external call is the ETH transfer inside `nonReentrant`. Independent review and live deployment verification remain launch responsibilities.
