# recording_revenue_share

A recording gives a share of itself to its composition, permanently.

A composition admin publishes `RecordingRevenueShareTerms` with a rate above 0%. A recording admin who chooses to share revenue with the composition gives it exactly `rate` of the recording's canonical native shares (checked with `recording_share::is_issuance`), and the `RecordingRevenueShare` holds them as a `RoyaltyPoolStake`. Nothing is minted. Anyone can register that stake in any currency both works have a canonical pool in, and sweep its royalties to the composition's own pool in that currency. The composition owns the stake: its admin can withdraw it.

This is a voluntary revenue share between two works, not a copyright license. It does not stand in for mechanical, performance or any other royalties owed under the law of a territory, and it does not replace any legal obligation of either party.

The composition becomes a holder of `rate` of the recording's shares, paid like every other holder. Pools pay registered stakes only, so the composition earns at least `rate`: exactly `rate` when every other share of the recording is staked, and more while some are not.

A composition without terms does not take part in revenue sharing. Recordings of it can still exist on-chain; platforms decide what to display.

## Objects

```
Composition
 ├─ RecordingRevenueShareTerms                                  derived from the composition, shared
 │   └─ RevenueShareRecordingKey(recording_id) → true ...       one dynamic field per revenue share
 └─ RoyaltyPool<Currency> ...                                   royalty_pool, one per currency

Recording
 ├─ RecordingRevenueShare                                       derived from the recording, shared
 │   └─ Option<RoyaltyPoolStake>                                the composition's stake
 └─ RoyaltyPool<Currency> ...                                   royalty_pool, one per currency
```

The pools belong to the works, not to the revenue share, and are created by [`royalty_pool`](../royalty_pool)'s `new_for_recording` and `new_for_composition`. The terms store their composition's ID; the revenue share stores both IDs. Listing the terms' dynamic fields lists the recordings sharing revenue with the composition, and each revenue share's address derives from its recording ID.

Authorization is ID-bound: `new` and `new_terms` authorize through `uid_mut(cap)`; `withdraw` and `set_rate` compare `cap.composition_id()` against the stored `composition_id` (`EUnauthorized` on mismatch); `register` verifies `composition_pool.work_id() == self.composition_id` (`EWrongPool`) and `royalty_pool::register_stake` verifies `stake.issuance_id() == recording_pool.issuance_id()`.

## API

| Function | Caller | Effect |
|---|---|---|
| `new_terms(composition, cap, rate: BPS): RecordingRevenueShareTerms` | composition admin | Creates the terms and returns them unshared; one per composition (a second aborts with `derived_object::EObjectAlreadyExists`), permanent (only the rate changes). Aborts with `composition::EUnauthorized` for another composition's cap or `EZeroRate` for a 0% rate |
| `share_terms(terms)` | anyone holding them | Shares the terms (aliased `terms.share()`) |
| `set_rate(terms, cap, rate: BPS)` | composition admin | Changes the rate for future revenue shares; checks `cap.composition_id() == terms.composition_id` (`EUnauthorized`) before checking rate or returning on unchanged rate. Aborts with `EZeroRate` for a 0% rate |
| `new(terms, recording, cap, issuance, shares, rate, ctx): RecordingRevenueShare` | recording admin | Shares the recording's revenue at the terms' rate; checks `recording.uid_mut(cap)`, verifies `terms.composition_id == recording.composition_id()` (`EWrongTerms`), `terms.rate == rate` (`EWrongRate`), `recording_share::is_issuance(issuance, recording_id)` and `shares.issuance_id() == object::id(issuance)` (`EWrongIssuance`), and `shares.value() == terms.rate.apply(issuance.supply())` (`EWrongShares`). Holds the cut as the composition's stake and marks the recording on the terms. Returns the revenue share unshared |
| `share(self)` | anyone holding it | Shares the revenue share |
| `register<Currency>(self, recording_pool, composition_pool, root)` | anyone | Checks `composition_pool.work_id() == self.composition_id` (`EWrongPool`) and registers the stake in `recording_pool`. The composition's `Currency` pool is passed read-only as proof that the composition accepts that currency. Aborts with `ENoStake` if withdrawn, `royalty_pool::EWrongIssuance` if `recording_pool` is for another work, or `royalty_pool::EStakeAlreadyRegistered` if already registered |
| `sweep<Currency>(self, composition, recording_pool, root): u64` | anyone | Claims the stake's royalties and sends them to the composition's canonical pool address; aborts `EWrongComposition` for another composition; returns 0 if withdrawn or not registered in `Currency`. Settles the recording pool first |
| `withdraw(self, cap): RoyaltyPoolStake` | composition admin | Checks `cap.composition_id() == self.composition_id` (`EUnauthorized`) and takes the stake out, e.g. to migrate it to a new pool type; the recording keeps its revenue share and stays listed on the terms. Final: nothing puts a stake back. Aborts with `ENoStake` if already withdrawn |
| `derive_address(recording)`, `recording_id`, `composition_id`, `stake`, `has_revenue_share(recording)` | view | Revenue share address from a recording; its fields; whether the recording has one |
| `derive_terms_address(composition)`, `recording_revenue_share_terms_rate`, `recording_revenue_share_terms_composition_id`, `has_terms(composition)`, `recording_revenue_share_terms_has_recording(terms, recording_id)` | view | Terms address from a composition; the terms' rate and composition (aliased `terms.rate()` and `terms.composition_id()`); whether the composition has terms; whether a recording shares revenue under them (aliased `terms.has_recording(recording_id)`) |

`new` takes the rate the recording admin agreed to and aborts with `EWrongRate` unless it is the terms' current rate, and with `EWrongShares` unless the recording admin gives exactly that rate's cut. A concurrent rate change therefore fails the transaction rather than applying a different rate, however the PTB computes the cut, and the recording admin can resubmit at the new public rate. A recording can share revenue with its composition once. `new` writes the terms' recording marker, so the revenue shares of one composition are sequenced with each other and with `set_rate`.

`new` checks canonical terms via `recording_share::is_issuance`, pinning supply to 100M shares at 6 decimals (`10^14` base units). Because terms refuse 0% (`EZeroRate`), the cut is always at least `10^10` base units and never zero, so `new` always creates a stake. At 100% the recording admin gives the whole supply and keeps no shares to stake.

## Setup

`new_terms`, `new`, `recording_share::issue`, and `royalty_pool` return objects unshared/unfrozen, so a recording is set up in one PTB before any revenue can reach it:

1. `recording_share::issue(&mut recording, &cap)` to obtain `(issuance, shares)`.
2. Split the cut from `shares` and call `terms.new(&mut recording, &cap, &issuance, cut, rate, ctx)`.
3. For each payout currency, `royalty_pool::new_for_recording(&mut recording, &cap, &issuance)`, then `register` the composition's stake in it, passing the composition's pool in that currency.
4. Wrap remaining shares as `RoyaltyPoolStake`, register in each pool, and transfer to holders.
5. `issuance.freeze()`, `royalty_pool::share` each pool, and `revenue_share.share()`.

Currencies are mutual opt-in: the stake can be registered only in a currency both works have opened a pool in, and only each work's admin can open its pools. `sweep` settles the recording pool first and sends claimed royalties to `royalty_pool::derive_composition_pool_address<Currency>(composition)`.

`register` and `sweep` take no `Clock`: `royalty_pool` reads time with `sui::clock::borrow()`.

## Trust and limits

- The rate is bounded on chain to 1 bps–100%: `EZeroRate` below, `BPS`'s own bound above.
- Off-terms issuances are refused by `new` (`EWrongIssuance`): a recording whose issuance slot was claimed with non-canonical terms cannot create a Miso revenue share.
- Revenue must be routed to the recording's canonical pools (`royalty_pool::derive_recording_pool_address`) for the cut to mean anything.
- The composition admin can `withdraw` the stake from any revenue share of the composition (for migration). Put the cap in a multisig or governance object to spread that trust.
- A revenue share is permanent within this package generation.

## Events

| Event | Fields | Bytes |
|---|---|---|
| `RecordingRevenueShareTermsCreatedEvent` | `terms_id`, `composition_id`, `rate_bps` | 66 |
| `RecordingRevenueShareTermsRateSetEvent` | `terms_id`, `composition_id`, `rate_bps` (only when rate changes) | 66 |
| `RecordingRevenueShareCreatedEvent` | `revenue_share_id`, `recording_id`, `composition_id`, `rate_bps`, `shares`, `stake_id` | 138 |
| `RecordingRevenueShareStakeWithdrawnEvent` | `recording_id`, `composition_id`, `stake_id` | 96 |
| `RecordingRevenueShareSweptEvent<Currency>` | `recording_id`, `composition_id`, `stake_id`, `value` | 104 |

## Errors

| Code | Constant | Location | Condition |
|---|---|---|---|
| 0 | `EWrongTerms` | `recording_revenue_share::recording_revenue_share` | `new` with another composition's terms |
| 1 | `EWrongShares` | `recording_revenue_share::recording_revenue_share` | `new` with a cut other than `rate` of the canonical supply |
| 2 | `ENoStake` | `recording_revenue_share::recording_revenue_share` | `register` or `withdraw` after stake was withdrawn |
| 3 | `EWrongIssuance` | `recording_revenue_share::recording_revenue_share` | `new` with a non-canonical/foreign issuance or shares from another issuance |
| 4 | `EWrongComposition` | `recording_revenue_share::recording_revenue_share` | `sweep` with another composition |
| 5 | `EWrongRate` | `recording_revenue_share::recording_revenue_share` | `new` with a rate other than the terms' current rate |
| 6 | `EZeroRate` | `recording_revenue_share::recording_revenue_share` | `new_terms` or `set_rate` with a 0% rate |
| 7 | `EUnauthorized` | `recording_revenue_share::recording_revenue_share` | `withdraw` or `set_rate` with another composition's admin cap |
| 8 | `EWrongPool` | `recording_revenue_share::recording_revenue_share` | `register` with another composition's pool |
| 1 | `EStakeAlreadyRegistered` | `royalty_pool::royalty_pool` | `register` when the stake is already registered in that pool |
| 3 | `EWrongIssuance` | `royalty_pool::royalty_pool` | `register` with another work's recording pool |
| 0 | `EUnauthorized` | `miso_music::composition` / `miso_music::recording` | `new_terms` or `new` with another work's admin cap |
| clever error | `EObjectAlreadyExists` | `sui::derived_object` | a second `new` for a recording, or a second `new_terms` for a composition |

## Build and test

```sh
sui move build -e testnet --lint --warnings-are-errors
sui move build -e mainnet --lint --warnings-are-errors
sui move test --coverage
```

## License

[Functional Source License 1.1, ALv2 Future License](./LICENSE.md) (FSL-1.1-ALv2). Any use except a Competing Use is permitted, and each version becomes Apache-2.0 two years after its release.
