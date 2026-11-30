# `royalty_pool`

> Accumulator-based royalty distribution: holders stake a work's canonical native shares, callers deposit revenue, and every deposit is split pro-rata with O(1) work per deposit and per claim.

A `RoyaltyPool<Currency>` distributes `Currency` payouts to holders of a work's canonical native `share::share::Share`. Each `miso_music` Recording and Composition has one canonical pool per payout currency, derived from the work and bound to its canonical `share::issuance::Issuance`, and every revenue stream for the work (sales, streams, merch) pays its holders through it. `RoyaltyPoolStake` holds a `share::share::Share` and is the single holder object for shares.

## How it works

The pool keeps a `cumulative_royalty_per_share` index. A deposit of `v` across `S` staked shares advances the index by `⌊(v · PRECISION + remainder) / S⌋` and keeps the rest in `remainder`, so deposit rounding never loses value; a registration records its debt as `shares · index` at full precision and a claim pays `⌊(shares · index − debt) / PRECISION⌋`, adding `royalty · PRECISION` back to the debt. Neither operation iterates over holders, so cost does not grow with the number of stakers.

The accounting is exact: a registration's lifetime payout is precisely `⌊shares · Δindex / PRECISION⌋`, sub-unit credit carries across claims without ever being inflated, and `balance · PRECISION == Σ(shares · index − debt) + remainder` holds at all times — the pool can never owe more than it holds, and no value is ever lost. `remainder` holds every scaled leftover not yet in the index: a deposit's rounding, and the sub-base-unit leftover of each stake that unregisters. With Miso's fixed share supply of `100_000_000_000_000` base units (`10^14`) and `PRECISION = 10^18`, `remainder` right after a deposit is strictly less than `10^-4` of one payout base unit. It is folded into a later index update against the stake set then registered, so this conservation guarantee does not promise exact attribution of those sub-base-unit remainders to the cohort present when they arose.

The `10^14` supply bound is enforced at pool creation: `new_for_recording` checks `recording_share::is_issuance(issuance, recording_id)` and `new_for_composition` checks `composition_share::is_issuance(issuance, composition_id)`. Off-terms issuances are refused (`EWrongIssuance`).

The fixed supply does not by itself bound lifetime deposits; the number of transactions does. The deposit numerator `value · PRECISION + remainder` needs at most 124 bits, and `remainder` is a `u128` in `value · PRECISION` units. Right after a deposit it is below `staked_shares`; each unregister then adds less than `PRECISION`. It never exceeds `balance · PRECISION < 2^124`, so it cannot overflow. Each deposit advances the index by less than `2^124`, so the `u256` index and `shares · index` or registration debt (`shares < 2^64`) cannot overflow before `2^68` maximum-sized deposits. Keep `PRECISION = 10^18`, the `u128` deposit intermediate, and `u256` index/debt: a `u128` scaled obligation would overflow on the 19th fully paid `u64::MAX` deposit cycle for a one-share position. Overflow aborts atomically.

Because `10^18 / 10^14 = 10,000` exactly, every positive deposit of `v` advances the index by at least `v * 10,000`. A continuously registered holder with `s` shares therefore receives at least `floor(s * total_deposits_during_registration / 10^14)` across claims and pending royalties. This is the fixed-total-supply minimum, not exact historical attribution to each changing registered group. Repeated membership changes can accumulate remainder differences over time; the `10^-4` bound applies to the outstanding remainder, not lifetime aggregate differences.

## Construction and identity

`royalty_pool::new_for_recording<Currency>(recording, cap, issuance)` and `royalty_pool::new_for_composition<Currency>(composition, cap, issuance)` take the work, its ID-bound admin cap, and its canonical `&Issuance`. They authorize via `uid_mut(cap)` (aborting `recording::EUnauthorized` / `composition::EUnauthorized` on mismatch), verify canonical terms via `recording_share::is_issuance` / `composition_share::is_issuance` (`EWrongIssuance` otherwise), and claim the pool's ID from the work under `RoyaltyPoolKey<Currency>()`. A pool cannot open until the work has a canonical issuance; a work whose issuance slot was claimed with off-terms can never open a pool. There is one pool per work and currency: a second one aborts with `derived_object::EObjectAlreadyExists`.

`royalty_pool::derive_recording_pool_address<Currency>`, `royalty_pool::derive_composition_pool_address<Currency>` and `royalty_pool::derive_release_recording_pool_addresses<Currency>` compute the address from the work object (or from a Release's recordings) and the currency; off-chain clients derive it from the work ID with the SDK. Funds sent to the address of an ID that is not a work are unrecoverable. Creation returns an unshared pool; callers register stakes and call `royalty_pool::share` in the same transaction, so waiting funds are settled to the registered stakes rather than collected by the first staker.

`royalty_pool_stake::new(shares, ctx)` consumes a positive `share::share::Share` (`EZeroShares` on zero), and `royalty_pool_stake::destroy` returns it after all registrations are removed (`EPoolsRegistered` otherwise). `register_stake` checks `stake.issuance_id() == self.issuance_id` (`EWrongIssuance` on mismatch), binding every stake to the pool's issuance. The wrapper never exposes mutable access to its principal while registered. A stake registers in each pool at most once; its registrations are keyed by pool ID. Anyone with `&mut RoyaltyPoolStake` can claim its royalties, so stakes must stay address-owned or wrapped by a module that gates access; a shared or carelessly wrapped stake is drainable.

**Only registered stakes earn.** Unstaked or unregistered shares earn nothing, and their portion goes to the registered stakes, so no revenue is ever stranded. This applies to every holder alike, including stakes held by other packages such as `recording_revenue_share`. Miso's publishing tooling creates each pool with the work's stakes, including a composition's revenue share, registered before `royalty_pool::share`, so no revenue arrives while a known stakeholder is unregistered.

## Honest addresses

Each payout currency has its own derived pool address under the work. Funds can be sent to the derived pool address before shares are issued or the pool exists, and stay there until the pool opens, a stake registers, and `settle` runs.

While `staked_shares == 0`, `deposit` aborts with `ENoStakedShares` (a zero deposit is still a no-op), and funds at the pool address keep accumulating and go to whoever registers next. Tooling should keep at least one stake registered with every pool that receives revenue.

Coins or funds in a currency other than the pool's `Currency` sent to a pool address are not recoverable: `receive_coins` and `settle` only handle the pool's own `Currency`.

## Settlement guard

Within one consensus commit the accumulator's settled snapshot is fixed, and a second accumulator withdraw from the same address in the same commit fails the whole transaction (a Move abort in `funds_accumulator::reserve_object_funds_for_withdrawal` with code 5, which Move cannot catch). Sui's `Clock` is set once per commit and never goes backwards. The pool keeps `last_settled_at_ms` and redeems from the accumulator at most once per clock timestamp, through `settle`:

1. If `clock::borrow().timestamp_ms() == last_settled_at_ms`, return 0.
2. Stamp `last_settled_at_ms` with the current time.
3. If no stake is registered, return 0; the funds stay at the pool address.
4. Redeem everything settled; if zero, return 0.
5. Fold it in like a deposit and emit `RoyaltyDepositedEvent`.

`settle`, `register_stake` and `unregister_stake` run this first, before any accounting change. Without the guard, anyone calling `settle` in every commit would make every other register or unregister in that commit fail. `claim_royalties` and `pending_royalties` do not settle and do not read the clock.

- Registering settles first, so funds already waiting go to the stakes registered before the newcomer.
- Unregistering settles first, so the leaving stake is credited for funds that arrived while it was registered, and returns its remaining royalties.
- A claimant who wants the latest funds calls `settle` before `claim_royalties`.

**Exit.** `unregister_stake` returns everything the stake can still claim as a `Balance<Currency>`; its sub-base-unit remainder stays in the pool's `remainder` and is paid out by the next deposit. No prior claim is needed.

## Recovery paths

Both recovery entries are **total**: a crank-facing call never aborts for having nothing to do; it returns 0 instead.

- `settle(pool, root)` redeems everything settled at the pool's own address (via Sui's funds accumulator) and folds it into the accumulator. Callers pass the immutable system `AccumulatorRoot` at `0xacc`; they do not pass the `Clock` or calculate or supply an amount. Returns the value deposited; returns 0 when this timestamp was already settled, when nothing is settled, or when the pool has no staked shares yet (the funds stay at the pool's address, unredeemed, until a stake registers).
- `receive_coins(pool, coins)` converts `Coin<Currency>` objects sent directly to the pool's address into funds at that same address, so a later `settle` can fold them in. It never deposits by itself. Returns the value converted; 0 for an empty vector. It emits no event.

Funded `settle` withdraws from the pool's address balance, which requires the `enable_object_funds_withdraw` protocol feature on the network.

The Move unit-test VM does not settle accumulators, so settled value is always 0 in unit tests. They cover the root wiring, the guard's stamping and skip paths, and the zero-return paths of `settle`. The funded settle path, including the same-commit double-withdraw failure the guard prevents, must be verified on localnet or a live network.

## Views

- `royalty_pool::work_id`, `royalty_pool::issuance_id`, `royalty_pool::staked_shares`, `royalty_pool::balance_value` (held for stakes, including sub-unit residue), `royalty_pool::cumulative_royalty_per_share` (scaled by `PRECISION`) and `royalty_pool::last_settled_at_ms`.
- `royalty_pool::pending_royalties(pool, stake)`: what `claim_royalties` would pay now (0 if not registered in this pool).
- `royalty_pool::derive_recording_pool_address<Currency>(recording)`, `royalty_pool::derive_composition_pool_address<Currency>(composition)` and `royalty_pool::derive_release_recording_pool_addresses<Currency>(release)`: the pool addresses, one per track for a Release, in tracklist order.
- `royalty_pool_stake::issuance_id`, `royalty_pool_stake::value`, `royalty_pool_stake::has_registration(stake, pool_id)` and `royalty_pool_stake::pool_ids` (the pools the stake is registered with).

## Event schemas

An indexer can rebuild every pool and stake from these events and the transaction envelope alone, without reading object storage. Pool events are phantom-typed as `Name<Currency>` and type object identities as `ID`. All payloads are fixed-size (BCS bytes below), far under Sui's 250 KiB per-event limit.

| Event | Fields | Bytes |
| --- | --- | --- |
| `RoyaltyPoolCreatedEvent<Currency>` | `pool_id`, `work_id`, `issuance_id` | 96 |
| `RoyaltyPoolStakeRegisteredEvent<Currency>` | `pool_id`, `stake_id`, `shares`, `staked_shares` | 80 |
| `RoyaltyDepositedEvent<Currency>` | `pool_id`, `value`, `balance`, `cumulative_royalty_per_share` | 80 |
| `RoyaltyClaimedEvent<Currency>` | `pool_id`, `stake_id`, `value`, `balance` | 80 |
| `RoyaltyPoolStakeUnregisteredEvent<Currency>` | `pool_id`, `stake_id`, `shares`, `value`, `balance`, `staked_shares` | 96 |
| `RoyaltyPoolStakeCreatedEvent` | `stake_id`, `issuance_id`, `shares` | 72 |
| `RoyaltyPoolStakeDestroyedEvent` | `stake_id`, `issuance_id`, `shares` | 72 |

- A new pool starts with zero balance, staked shares and index.
- `shares` is the stake's share count; `value` is the `Currency` moved. `balance`, `staked_shares` and `cumulative_royalty_per_share` are the pool's values after the action.
- `RoyaltyDepositedEvent` is emitted by `deposit` and by a positive `settle` (including the settle inside register and unregister, which precedes their own event). A zero deposit is a silent no-op.
- `RoyaltyClaimedEvent` is emitted for positive claims only.
- Registration debt stays derived: a registration's debt is `shares · cumulative_royalty_per_share` (the index from the pool's latest deposit event, or 0), and each claim adds `value · PRECISION`. Pending royalties follow from the formula in "How it works".
- Not emitted: `remainder` (internal; the emitted index already includes it) and `last_settled_at_ms` (the settle guard's stamp, written by every settle attempt; it is not pool data). Sharing, `receive_coins` and views emit nothing.

## Errors

| Code | Constant | Module | Condition |
| --- | --- | --- | --- |
| 0 | `ENoStakedShares` | `royalty_pool` | `deposit` with non-zero balance when `staked_shares == 0`. |
| 1 | `EStakeAlreadyRegistered` | `royalty_pool` | `register_stake` when the stake is already registered in this pool. |
| 2 | `ERegistrationNotFound` | `royalty_pool` | `unregister_stake` or `claim_royalties` for a stake not registered in this pool. |
| 3 | `EWrongIssuance` | `royalty_pool` | `new_for_recording` / `new_for_composition` with a non-canonical or foreign issuance, or `register_stake` with a stake from another issuance. |
| 0 | `EZeroShares` | `royalty_pool_stake` | `new` called with a zero-value `Share`. |
| 1 | `EPoolsRegistered` | `royalty_pool_stake` | `destroy` called while the stake still has pool registrations. |

## Integrator notes

- **Canonical issuance required.** A pool requires a canonical `Issuance` from `composition_share` or `recording_share` and accepts only stakes of that issuance (`EWrongIssuance`).
- **Pre-issuance revenue.** Revenue sent to `derive_*_pool_address` before issuance or pool creation waits at that address until a pool opens, at least one stake registers, and `settle` runs.
- **Holder object.** `RoyaltyPoolStake` (`key, store`) is the sole holder object for shares; an unregistered stake works as a certificate and fits into `escrow`, `party_wallet`, `player_wallet`, and `player_storage`.
- **No `Clock` argument.** The pool reads time via `sui::clock::borrow()`, so `settle`, `register_stake` and `unregister_stake` take no `Clock` parameter.

## License

[Functional Source License 1.1, ALv2 Future License](./LICENSE.md) (FSL-1.1-ALv2). Any use except a Competing Use is permitted, and each version becomes Apache-2.0 two years after its release.
