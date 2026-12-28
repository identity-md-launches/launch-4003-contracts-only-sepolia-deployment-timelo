# TimeLockMerkleDropH13

Hour 13 of 24 in the cee.wtf Secret Santa (#simsanta) drop — **Non-Latin Collations: Hangul, Tibetan, Burmese Above ASCII**.

The vault records the first accepted submission per index. Claims cost only network gas and distribute no assets. The metadata getters return `TLMD13` and a total supply of zero. There is no token, fee, pause switch, proxy, upgrade path or root setter.

## What a claim proves

**Anyone can claim any unused index during the window.** The contract checks the supplied `bytes32` directly with `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`. OpenZeppelin returns the input unchanged for an empty proof, so the public root itself verifies with `[]`. The contract never derives the leaf from the caller or index. A proof can be copied, submitted first by someone else, and reused at other indices.

Treat a record as evidence of who submitted a hash first at that index. Never use it alone to authorize a reward or establish a participant's identity. The organizer should publish the intended index mapping, leaf encoding and sorted-pair proofs, and independently validate eligibility for any off-chain use. Only the root was supplied. The success tests exercise the empty path against the actual vault. No nonempty campaign proof was available for an end-to-end check.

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

The source targets Solidity `^0.8.24`. The `solc_0_8_24` profile pins 0.8.24. The default launch build pins 0.8.26 to compile the protected tests with their exact pragma. Both target Shanghai with 200 optimizer runs, the Yul optimizer disabled and no appended metadata. Both builds produce the same ABI and 2,518-byte runtime. Their creation bytecode differs, so the launch service must use the **same default build** for CREATE2 address prediction and deployment.

| Local build check | Keccak-256 |
| --- | --- |
| Default creation code, 2,550 bytes | `0x2e72a9aba229fd1f39f24b6e104d545aa94f92f63c96b4997b1d630d879dc382` |
| Deployed runtime, both profiles | `0x114a36edaf48e94d49cc139793a44c6c66134fb890454d7d1770fd83a135fc6a` |

## After launch

- The launch service should verify the source, runtime, owner and constants on Sepolia before publishing the confirmed address. No configuration transactions or library deployments are needed.
- Participants can call `verifyLeaf(leaf, proof)` at any time. Check `isWindowOpen()` and `isClaimed(index)`, then submit `claim(index, leaf, proof)` with zero ETH. The inclusion block's timestamp determines eligibility. The checks run in order and revert with `NotYetUnlocked`, `DropExpired`, `AlreadyClaimed` or `InvalidProof`.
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

Forge flags the timestamp comparisons, narrowing cast and possible reentrancy. The window uses block time by design, and the expiry check bounds the value before conversion to `uint64`. Claim verification and bitmap updates use internal library calls. The sole external call is the ETH transfer inside `nonReentrant`. Independent review and live deployment verification remain launch responsibilities.
