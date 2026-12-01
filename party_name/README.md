# party_name

A party's display name, stored as one `String` dynamic field on the party's
UID. Core `Party` holds no display data, so the name is its own slice: renames
touch only this field and emit only the name, separate from the
whole-card `party_profile`. Each changed set emits the new name, an existing
clear emits the party ID; equal replacements and absent clears are silent.

## What it stores

- Key: `PartyNameKey()` (unit struct — one name per party).
- Value: `String`, 1 to 200 bytes (`MAX_NAME_LENGTH = 200`).
- `set_name` replaces in place. `clear_name` removes the dynamic field
  (storage reclaimed) and is a no-op when no name is set.

## API

All writes require `&PartyAdminCap` for the exact party; a wrong cap aborts
with `EUnauthorized` at `miso_party::party`.

### Writes (cap-gated)

| Function | Description | Aborts |
|---|---|---|
| `set_name(party, cap, name)` | Create or replace the name; a changed value emits `PartyNameSetEvent` | `EEmptyName`, `ENameTooLong` (checked before authorization); wrong cap at `miso_party::party` |
| `clear_name(party, cap)` | Remove the name and emit `PartyNameClearedEvent`; no-op when none is set | wrong cap at `miso_party::party` |

### Views

| Function | Returns |
|---|---|
| `has_name(party)` | `bool` — whether the party has a name |
| `name(party)` | `&String` — the party's name; aborts `ENoName` (1) when none is set |

## Events

| Event | When | Payload |
|---|---|---|
| `PartyNameSetEvent` | Name created or changed via `set_name` | `party_id: ID`, `name: String` |
| `PartyNameClearedEvent` | Existing name removed via `clear_name` — not emitted when the call is a no-op | `party_id: ID` |

## Errors

| Code | Constant | Condition |
|---|---|---|
| 0 | `EEmptyName` | `name` is empty |
| 1 | `ENoName` | `name()` with no name set |
| 2 | `ENameTooLong` | `name` exceeds `MAX_NAME_LENGTH` (200 bytes) |

Both writes also surface `EUnauthorized` (0) at `miso_party::party` on a
wrong cap.

## Dependencies

- [`miso_party`](https://github.com/misofm/party-protocol) at
  `b16e05982844453b286937cc085d573a92d7cea4` — the `Party` authorization
  core, the first generation without a core name.

This is an exact Git pin; the manifest has no local-path dependencies.

## Integrator notes

- **Set it at creation.** A party has no name until `set_name` runs. Call it
  in the same transaction as `party::new` and `party.share` so a shared party
  is never nameless. The first set emits `PartyNameSetEvent` after
  `PartyCreatedEvent`.
- **200-byte length cap.** `set_name` enforces `name.length() <= 200`
  (`MAX_NAME_LENGTH`), matching `credit::MAX_DISPLAY_NAME_LENGTH`.
- **Names are unverified claims.** The string is user-controlled; sanitize
  before rendering and choose which identities to trust.
