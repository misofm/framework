# record_sale_allowance

`record_sale_allowance` buys Records through [`record_sale`](../record_sale) on
someone else's behalf, paid from a funder's address balance under a native
`sui::allowance`. The funder issues an allowance bound to this package's
`witness::Witness`. Its spender can then spend only through `purchase`: exactly
a Pressing's price, into `record_sale::sale::purchase`, with the Record
transferred to the recipient the spender names. The spender can't move the
funds anywhere else, and Sui enforces the allowance's limits on every spend.

For Miso, the funder is a hardware wallet that holds USDC. The spender is the
card-payments Worker, and the recipient is the buyer who paid by card.

## What it stores

Nothing of its own: no object, dynamic field or registry. The state is Sui's:

- `Allowance<Balance<Currency>>` (shared) holds the funder, spender, app
  (`record_sale_allowance::witness::Witness`), limits and spend so far.
- `AllowanceCap<Balance<Currency>>` is sent to the funder. It can't be
  transferred, and it is the only way to revoke the allowance.

## API

### Writes

Neither function takes a capability. `issue` accepts only a proposal the
funder made as its transaction's sender. `purchase` spends only when the
transaction's sender is the allowance's spender.

| Function | Description | Aborts |
|---|---|---|
| `issue<Currency>(proposal, ctx)` | Shares the allowance in `proposal`, accepting it with this package's `SettingsPermit`. The funder makes the proposal in the same PTB with `sui::allowance::propose_for_app<Balance<Currency>, Witness>`; its `AllowanceCap` goes to the funder. | `allowance::EWrongApp` |
| `purchase<Currency>(allowance, pressing, release, license, withdrawal, recipient, reference, ctx)` | Spends `withdrawal` from `allowance` with this package's `SpendPermit`, buys the Pressing's next Record with it, emits `RecordPurchasedEvent<Currency>` and transfers the Record to `recipient`. Returns nothing. | `EReferenceTooLong`; then `allowance`, `record_sale` and `record` aborts (see Errors) |

### Views

None. `sui::allowance`'s accessors read the allowance: `settings()` (with
`funder`, `spender`, `app`, `lifetime_cap`, `expiration_timestamp_ms`,
`rate_limit`), `current_spend()`, and a rate limit's `limit()` and `spent()`.

## Events

| Event | When | Payload |
|---|---|---|
| `RecordPurchasedEvent<Currency>` | Every `purchase` | `allowance_id`, `record_id`, `pressing_id`, `recipient`, `price`, `reference` |

- `price` is the spent amount, which `record_sale` requires to equal the sale's
  price.
- `recipient` is the address the Record was transferred to, in the same call.
- The event is 137 BCS bytes plus `reference` (at most 32 bytes).
- The same transaction also emits `record_sale`'s `RecordSoldEvent<Currency>`,
  `record`'s `RecordCreatedEvent<record_sale::witness::Witness>` and
  `release_license`'s `ReleaseRevenueForwardedEvent<Currency>`.

## Errors

| Code | Constant | Condition |
|---|---|---|
| 0 | `EReferenceTooLong` | `purchase`: `reference` is longer than `MAX_REFERENCE_LENGTH` (32 bytes) |

From the packages it calls, in the order `purchase` reaches them:

| Location | Constant | Condition |
|---|---|---|
| `sui::allowance` | `EWrongApp` | `issue`: the proposal is for another app. `purchase`: the allowance has no app, or another one |
| `sui::allowance` | `ENotSpender` | The sender is not the allowance's spender |
| `sui::allowance` | `EWrongAllowance`, `EWrongFunder` | The withdrawal is for another allowance, or from another address |
| `sui::allowance` | `ENotStarted`, `EExpired` | Before the allowance's start, or at or after its expiry |
| `sui::allowance` | `EExceedsLifetimeCap`, `EExceedsRateLimit` | The spend would pass the lifetime cap, or the current window's limit |
| `record_sale::sale` | `EWrongRelease`, `ENoSale`, `EWrongCurrency`, `ENotStarted`, `EWrongPayment` | As in [`record_sale`](../record_sale); `EWrongPayment` when the withdrawal is not exactly the price |
| `record::record` | `EWrongReleaseLicense`, `ELicenseNotAuthorized` | The license belongs to another release or lacks recording consent. |
| `record::pressing` | `EIssuanceNotAuthorized`, `EMaxSupplyReached` | `record_sale` is not authorized on the Pressing, or it is sold out |

## Dependencies

- `record_sale` (local): the sale `purchase` buys through.
- `record` (local): `Pressing`.
- `release_license` (local): `ReleaseLicense`.
- `miso_music` (Git, `misofm/music-protocol` at
  `824594399a0c0f7de15e96800bbcbbb3427be6d2`, the revision `record_sale` pins):
  `Release`.
- `bps` (Git, `unconfirmedlabs/bps` at
  `4ca1972a67d35c972ca567de7b08315e3778e52b`, test mode only): the test
  license's splits.
- The Sui framework provides `sui::allowance`, which needs `enable_allowances`
  (on for mainnet and testnet). `std::internal` makes the permits.

## Integrator notes

- **Publish it immutable before any allowance names it.** An upgrade could add a
  module function that makes `Permit<Witness>` and spends without these checks.
  Publish, call `package::make_immutable` in the same PTB, confirm no
  `UpgradeCap` remains, and only then issue allowances. A republished package
  has a different `Witness` type, so an allowance issued for one generation
  can't be spent through another.
- **Issuing** is one PTB from the funder:
  `allowance::propose_for_app<Balance<USDC>, Witness>(name, spender,
  lifetime_cap, start_ms, expiry_ms, rate_limit)`, then
  `record_sale_allowance::issue<USDC>(proposal)`. Sui requires a lifetime cap or
  a rate limit, and an expiry or a rate limit. For example,
  `periodic_rate_limit(86_400_000, limit)` with no expiry allows at most `limit`
  per day, counted from the first spend.
- **Purchasing** is one PTB from the spender. The withdrawal is a transaction
  input:
  `tx.withdrawal({ from: 'allowance', allowance, funder, amount: price, type })`
  (`@mysten/sui` 2.38). The amount must be exactly the sale's price. The spender
  pays its own gas.
- **The funds must be in the funder's address balance.** `Coin<Currency>`
  objects the funder holds don't count until they are sent to its address
  balance (for example `coin::send_funds` to itself).
- **What a compromised spender can do:** buy Records, for any recipient and
  Pressing, up to the allowance's limits, until the funder revokes. Every spent
  unit goes to a release's royalty pools through `record_sale`. It can't withdraw
  funds to an address. The remaining exposure is buying Records of a release the
  attacker earns from; the rate limit bounds it.
- **There's no per-purchase cap.** A spender can split any total into purchases
  under a cap, so a per-purchase cap would bound nothing the rate limit doesn't
  already. Per-buyer and per-order limits belong to the spender's own service.
- **Revoking** is `allowance::revoke(cap, allowance)` from the funder. It deletes
  the allowance at once. To change the spender (for example to rotate its key),
  revoke the allowance and issue a new one: this package exposes no
  `rotate_spender`.
- **The buyer is `recipient`, not the transaction's sender.** The sender is the
  spender, and the funds come from the funder, so neither the sender nor the
  sender's balance change identifies the buyer. Receipts, histories and indexers
  read the buyer from `RecordPurchasedEvent.recipient`.
- **`RecordAccess` is not created.** `record_access::new` names `ctx.sender()`,
  which here would be the spender. The recipient creates the Record's access
  itself (`record_access::new` with its Record) before holder-only content
  opens.
- **`reference`** is free-form data for the spender's own bookkeeping, at most
  32 bytes, and is not checked for uniqueness. Miso puts the SHA-256 of the
  buyer's signed order there, so a purchase can be matched to its order and
  found again after a crash. Preventing a second purchase for the same order is
  the spender service's job.
- Every purchase mutates the shared `Allowance` as well as the shared Pressing.
  Purchases from one allowance are ordered by consensus.

## Verify

Requires Sui CLI 1.84.1 or a compatible toolchain:

```bash
make verify
```

This runs the Move tests, then confirms the three privacy fixtures fail to
compile: an outside package can't pack `Witness`, call `witness::permit`, or
make `Permit<Witness>` with `std::internal`. See [security](SECURITY.md) for the
invariants and trust boundaries.

## License

[Functional Source License 1.1, ALv2 Future License](./LICENSE.md)
(FSL-1.1-ALv2). Any use except a Competing Use is permitted, and each version
becomes Apache-2.0 two years after its release.
