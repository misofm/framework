# Security

## Invariants

- External packages cannot construct `record_sale_allowance::witness::Witness`,
  call its package-visible `permit`, or make `std::internal::Permit<Witness>`
  (three compile-fail fixtures).
- `Permit<Witness>` is made only inside `issue` and `purchase`. So an allowance
  bound to `Witness` is accepted only by `issue`, and spent only by `purchase`.
- `purchase` spends only when `sui::allowance` accepts the spend: the sender is
  the allowance's spender, the withdrawal is the allowance's and debits its
  funder, the allowance has started and not expired, and the spend fits the
  lifetime cap and the rate limit.
- Everything spent goes to `record_sale::sale::purchase`, which requires exactly
  the price and forwards all of it to the release's royalty pools. Nothing stays
  in this package, and no path returns a `Balance` or `Coin` to the caller.
- The Record is transferred to `recipient` in the same call, and
  `RecordPurchasedEvent` reports that recipient and the amount actually spent.
- The package stores nothing and has no admin capability.

## Trust boundaries

The **funder** chooses the spender and the limits when it issues an allowance,
and can revoke it at any time with its `AllowanceCap`. It cannot be made to pay
more than those limits.

The **spender** chooses which Pressing to buy and who receives the Record. A
compromised spender key can buy Records for any recipient, from any Pressing on
sale, until the window's or lifetime limit runs out. That includes Pressings of
a release whose royalties it earns, which is the only way it can turn the
allowance into money for itself. Set the limits to what the spender's service
needs, and revoke on compromise.

The package must be immutable before any allowance names its `Witness`.
Retaining the `UpgradeCap` would let later code make `Permit<Witness>` and spend
an allowance without these checks.

Who may buy, how much, and for whom (per-buyer limits, proof of payment, the
buyer's address) is the spender service's to decide. This package records the
service's choice; it does not check it.

## Verification

`make verify` runs the unit tests and the privacy fixtures. The tests cover a
purchase end to end (allowance issued, Record delivered to the recipient, the
tracks paid, the spend counted), every `sui::allowance` refusal `purchase` can
reach, a wrong payment, a sold-out Pressing, and an overlong reference.

Report suspected vulnerabilities privately through this repository's GitHub
Security Advisory workflow before public disclosure.
