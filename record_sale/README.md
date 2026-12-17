# record_sale

`record_sale` is the first-party fixed-price sales package for Miso Records on
Sui. The Pressing's admin authorizes the sale with its price and start time in
one call; its only state is that sale, stored on the Pressing. There is no
global sale, IssuanceMethod or listing object.

```text
Release
└── PressingKey(edition) → Pressing
    ├── RecordKey(number) → Record
    └── RecordSaleKey() → RecordSale<Currency> { price, starts_at_ms }   (dynamic field)
```

A purchase requires a fully authorized release license. The pressing must authorize record_sale, the
Pressing holds a `RecordSale<Currency>` under `RecordSaleKey()`, and the clock
has reached `starts_at_ms`. The key is not currency-typed, so a Pressing has at
most one sale, in one currency: the value's type.
Sales consume the Pressing's mandatory, immutable supply cap, shared with every
other issuance method. Destruction does not
replenish this lifetime cap. Editions are `u16` values created sequentially from
1 by the Record package.

## Sale flow

The release administrator licenses the Release with its splits through
[`release_license`](../release_license), and every track's recording admin
authorizes it there. The release administrator also
creates a Pressing, authorizes the sale at its price, and shares it:

```move
let license = release_license::release_license::new(&mut release, &release_cap, splits);
license.share();
record_sale::sale::authorize<SUI>(
    &mut pressing,
    &pressing_cap,
    1_000_000_000,
    starts_at_ms, // 0, or any time already past: on sale at once
);
pressing.share();
```

Buyers pass the mutable Pressing, its Release, the Release's `ReleaseLicense`,
and a `Balance<Currency>`. `purchase` returns the Record; the PTB must
transfer or otherwise consume it. `purchase`, `update` and `is_started` read the
time with `sui::clock::borrow()`, so callers no longer pass the `Clock` (`0x6`)
and it is not a transaction input.

```move
let record = record_sale::sale::purchase(&mut pressing, &release, &license, payment);
transfer::public_transfer(record, recipient);
```

- `purchase` accepts exactly the price, aborting `EWrongPayment` (1) otherwise.
  A price of 0 is free, paid with a zero `Balance`; a free sale emits a
  `RecordSoldEvent` with a price of 0 and forwards nothing.
- **Tips are separate.** Pay what you want is a price (often 0) plus a tip the
  client sends in the same PTB with `release_license::forward`, which pays the
  same pools by the same splits:

  ```move
  let record = record_sale::sale::purchase(&mut pressing, &release, &license, price_payment);
  release_license::release_license::forward(&license, &release, tip);
  ```

  The tip appears only in `ReleaseRevenueForwardedEvent`; nothing on-chain
  depends on it.
- **A sale starts at `starts_at_ms`.** `purchase` aborts `ENotStarted` (7) while
  `sui::clock::borrow().timestamp_ms() < starts_at_ms`. A start of 0, or any
  time already past, sells at once. There is no end time: once a sale starts, it
  runs until the Pressing sells out or its admin revokes record_sale.
- **Before it starts, a sale can change.** `update<Currency>` sets a new price and
  start with the `PressingAdminCap`, any number of times, until the sale starts;
  from `starts_at_ms` on it aborts `EStarted` (8), so buyers never see a price or
  start change once they can buy. A new start at or before now opens the sale at
  once. An update that changes nothing is a no-op with no event. The currency
  can't change: it is the sale's type.
- **One sale, forever.** `authorize` writes the sale once; there is no way to
  remove it or add another currency. Authorizing again aborts in `record`
  (`EIssuanceAlreadyAuthorized`), or with `ESaleExists` (5) after a revoke, in
  any currency. A different currency, or a different price after the start, is
  a different pressing or edition.
- **There is no pause.** The Pressing's admin can only remove record_sale as a
  issuance method with `revoke_issuance`. Authorizing it again through
  `record` restores the sale at its original price.
- Paying in another currency aborts with `EWrongCurrency` (6), and a Pressing
  with no sale aborts with `ENoSale` (4).
- `authorize` takes the pressing, its admin cap, the price and start time. It may
  run before recording consent is complete. On purchase, `record::new` checks the
  supplied license against the pressing and requires every recording's consent.
- `has_sale` reports whether the Pressing has a sale and `is_currency<Currency>` whether it is
  in `Currency`; `price<Currency>`, `starts_at_ms<Currency>` and
  `is_started<Currency>` read it, aborting `ENoSale` when there is none and
  `EWrongCurrency` in another currency.
- The returned Record stores no sale data. The currency type and price are in
  the sale's `RecordSoldEvent<Currency>`. The sender can be buying for someone else.

All proceeds go straight to the royalty pools of the Release's tracks through
`release_license::forward`: each track's pool address receives its share of the
Release's basis-point splits, rounded down, and the rounding remainder goes to the
license's address, where anyone can forward it later. Recording holders can claim
their share after the next settle; the composition's cut reaches its own pool when
anyone calls `recording_revenue_share::sweep`, and the composition's holders claim it
after that pool settles. A `Release` other than the Pressing's aborts with
`EWrongRelease`, and a license for another Release aborts in `record::new`.

## Errors

| Code | Name | Raised by |
|---|---|---|
| 0 | `EWrongRelease` | `purchase` received a Release for a different pressing. |
| 1 | `EWrongPayment` | `purchase` requires exactly the configured price. |
| 0 | `record::EWrongReleaseLicense` | The license belongs to another Release. |
| 1 | `record::ELicenseNotAuthorized` | At least one recording has yet to authorize. |
| 4 | `ENoSale` | `purchase`, `update` and the views: the Pressing has no sale |
| 5 | `ESaleExists` | `authorize`: a revoked sale stays, so authorizing it again, in any currency, aborts |
| 6 | `EWrongCurrency` | `purchase`, `update` and the views: the sale is in another currency |
| 7 | `ENotStarted` | `purchase`: before `starts_at_ms` |
| 8 | `EStarted` | `update`: from `starts_at_ms` on |

A foreign `PressingAdminCap` (checked first by `authorize` and `update`), a second `authorize`, a revoked sale and a sold-out
Pressing abort in `record` (`EUnauthorized`, `EIssuanceAlreadyAuthorized`,
`EIssuanceNotAuthorized`, `EMaxSupplyReached`).

## Witness authority

The authorized identity is exactly:

```text
record_sale::witness::Witness
```

`Witness` has only `drop`; its constructor is `public(package)`. Production code
constructs and immediately consumes it only inside `sale::purchase`. The privacy
fixtures prove that an external package can neither pack `Witness()` nor call
`witness::new()`.

## Publication

The package must be made immutable before any Pressing authorizes its Witness.
Publish the package, consume its `UpgradeCap` with `package::make_immutable`, verify
that the capability is gone, and only then authorize
`record_sale::witness::Witness`.

## Events

| Event | Fields |
|---|---|
| `SaleAuthorizedEvent<Currency>` | `pressing_id`, `price`, `starts_at_ms` |
| `SaleUpdatedEvent<Currency>` | `pressing_id`, `price`, `starts_at_ms` |
| `RecordSoldEvent<Currency>` | `record_id`, `pressing_id`, `price` |

`SaleAuthorizedEvent<Currency>` and `SaleUpdatedEvent<Currency>` (48 BCS bytes each)
carry the price and start, so indexers track every sale from events alone. A sale emits `RecordSoldEvent<Currency>` (72 BCS
bytes) with the price; `record`'s `RecordCreatedEvent<record_sale::witness::Witness>`
announces the Record, and `release_license`'s
`ReleaseRevenueForwardedEvent<Currency>` the forwarded payment, when it pays the
tracks.

## Verify

Requires Sui CLI 1.84.1 or a compatible toolchain:

```bash
make verify
```

This runs the Move tests, including the complete ownership and proceeds flow,
then confirms both external witness-construction probes fail for the expected
privacy diagnostics.

See [architecture](docs/ARCHITECTURE.md) and [security](SECURITY.md) for the
invariants and trust boundaries.

## License

[Functional Source License 1.1, ALv2 Future License](./LICENSE.md)
(FSL-1.1-ALv2). Any use except a Competing Use is permitted, and each version
becomes Apache-2.0 two years after its release.
