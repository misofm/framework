# composition_share

Issues Miso's canonical fixed-supply native shares for a `miso_music::composition::Composition` and defines the canonical-issuance predicate checked by the economics layer (`royalty_pool`). Shares are issued lazily when a composition needs them rather than at composition creation.

## What it stores

- Defines no package-private dynamic-field key of its own. Issuing claims `share::issuance::IssuanceKey()` on the composition's `UID` via `issuance::new`, producing one permanent `share::issuance::Issuance` per composition with `SUPPLY = 100_000_000_000_000` (100,000,000 shares) and `DECIMALS = 6`.

## API

### Writes (cap-gated)

| Function | Description | Aborts |
|---|---|---|
| `issue(composition, cap)` | Calls `issuance::new(composition.uid_mut(cap), SUPPLY, DECIMALS)`, emits `CompositionSharesIssuedEvent`, and returns `(Issuance, Share)`. | `composition::EUnauthorized`, `derived_object::EObjectAlreadyExists` |

### Views

| Function | Returns |
|---|---|
| `supply()` | Canonical total supply (`100_000_000_000_000`). |
| `decimals()` | Canonical display decimals (`6`). |
| `is_issuance(issuance, composition_id)` | `true` iff `issuance.parent_id() == composition_id`, `supply == SUPPLY`, and `decimals == DECIMALS`. |

## Events

| Event | When | Payload |
|---|---|---|
| `CompositionSharesIssuedEvent` | `issue` succeeds (in addition to `issuance::IssuanceCreatedEvent`) | `composition_id: ID`, `issuance_id: ID`, `supply: u64`, `decimals: u8` |

## Errors

None of its own. Aborts surface from `miso_music::composition` (`EUnauthorized`) and `sui::derived_object` (`EObjectAlreadyExists`).

## Dependencies

- `miso_music`: `Composition` and `CompositionAdminCap` (local path during development; pinned Git SHA before publish).
- `share` (`unconfirmedlabs/share`): native `Issuance` and `Share` primitives (local path during development; pinned Git SHA before publish).

## Integrator notes

- **One issuance per composition, ever.** `issuance::new` permanently claims `IssuanceKey()` on the composition's `UID`. Calling `issue` a second time aborts `derived_object::EObjectAlreadyExists`, even if the admin cap changed hands.
- **Frozen `Issuance`.** `issue` returns `(Issuance, Share)` with the `Issuance` unfrozen so the caller can open pools or stake shares in the same PTB, then call `issuance.freeze()`.
- **Canonical terms.** The economics layer accepts only an issuance for which `is_issuance(issuance, composition_id)` is `true`. A cap holder who calls `issuance::new` directly with custom terms permanently occupies the composition's slot, preventing Miso pools from ever opening for that composition.
- **Cap transfer before issuance.** Whoever holds `CompositionAdminCap` when `issue` is called receives the entire supply. Before accepting a cap transfer, check whether an `Issuance` already exists at `issuance::derive_address(composition_id)` and verify its terms.
