# recording_share

Issues Miso's canonical fixed-supply native shares for a `miso_music::recording::Recording` and defines the canonical-issuance predicate checked by the economics layer (`royalty_pool` and `recording_revenue_share`). Shares are issued lazily when a recording needs them rather than at recording creation.

## What it stores

- Defines no package-private dynamic-field key of its own. Issuing claims `share::issuance::IssuanceKey()` on the recording's `UID` via `issuance::new`, producing one permanent `share::issuance::Issuance` per recording with `SUPPLY = 100_000_000_000_000` (100,000,000 shares) and `DECIMALS = 6`.

## API

### Writes (cap-gated)

| Function | Description | Aborts |
|---|---|---|
| `issue(recording, cap)` | Calls `issuance::new(recording.uid_mut(cap), SUPPLY, DECIMALS)`, emits `RecordingSharesIssuedEvent`, and returns `(Issuance, Share)`. | `recording::EUnauthorized`, `derived_object::EObjectAlreadyExists` |

### Views

| Function | Returns |
|---|---|
| `supply()` | Canonical total supply (`100_000_000_000_000`). |
| `decimals()` | Canonical display decimals (`6`). |
| `is_issuance(issuance, recording_id)` | `true` iff `issuance.parent_id() == recording_id`, `supply == SUPPLY`, and `decimals == DECIMALS`. |

## Events

| Event | When | Payload |
|---|---|---|
| `RecordingSharesIssuedEvent` | `issue` succeeds (in addition to `issuance::IssuanceCreatedEvent`) | `recording_id: ID`, `issuance_id: ID`, `supply: u64`, `decimals: u8` |

## Errors

None of its own. Aborts surface from `miso_music::recording` (`EUnauthorized`) and `sui::derived_object` (`EObjectAlreadyExists`).

## Dependencies

- `miso_music`: `Recording` and `RecordingAdminCap` (local path during development; pinned Git SHA before publish).
- `share` (`unconfirmedlabs/share`): native `Issuance` and `Share` primitives (local path during development; pinned Git SHA before publish).

## Integrator notes

- **One issuance per recording, ever.** `issuance::new` permanently claims `IssuanceKey()` on the recording's `UID`. Calling `issue` a second time aborts `derived_object::EObjectAlreadyExists`, even if the admin cap changed hands.
- **Frozen `Issuance`.** `issue` returns `(Issuance, Share)` with the `Issuance` unfrozen so the caller can open pools or stake shares in the same PTB, then call `issuance.freeze()`.
- **Canonical terms.** The economics layer accepts only an issuance for which `is_issuance(issuance, recording_id)` is `true`. A cap holder who calls `issuance::new` directly with custom terms permanently occupies the recording's slot, preventing Miso pools or revenue shares from ever opening for that recording.
- **Cap transfer before issuance.** Whoever holds `RecordingAdminCap` when `issue` is called receives the entire supply. Before accepting a cap transfer, check whether an `Issuance` already exists at `issuance::derive_address(recording_id)` and verify its terms.
