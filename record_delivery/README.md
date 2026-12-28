# record_delivery

A pressing administrator can issue a numbered Record and send it directly to a recipient.
The pressing must authorize this module's witness, and every delivery also requires the
matching pressing admin cap. This lets an administrator send a copy directly, even while a public sale is open.

## What it stores

No additional objects or dynamic fields. Each delivery consumes one unit of the
pressing's lifetime supply and uses its next number. Multiple copies can go to one address.

## API

### Writes (cap-gated)

| Function | Description | Aborts |
|---|---|---|
| `deliver(pressing, cap, license, recipient)` | Checks the cap, mints through `record::new`, emits the delivery event and transfers the Record to `recipient`. Returns nothing. | See Errors below. |

### Views

None. Use the views in [record](../record).

## Events

| Event | When | Payload |
|---|---|---|
| `record::record::RecordCreatedEvent<record_delivery::delivery::Witness>` | The pressing issues a copy | `record_id`, `pressing_id`, `release_id`, `edition`, `number` |
| `record_delivery::delivery::RecordDeliveredEvent` | The module sends the copy | `pressing_id`, `record_id`, `recipient` |

Join these events by `record_id` and count the issuance once. A direct delivery emits no sale
or revenue event. A zero-price sale still emits a sale event.

## Errors

| Code | Constant | Condition |
|---|---|---|
| 0 | `delivery::EWrongPressingCap` | The cap controls a different pressing. |
| 0 | `record::EWrongReleaseLicense` | The license is for another release. |
| 1 | `record::ELicenseNotAuthorized` | At least one recording has yet to authorize. |
| 3 | `pressing::EIssuanceNotAuthorized` | The pressing has not authorized this witness or revoked it. |
| 4 | `pressing::EMaxSupplyReached` | The pressing has issued its maximum number of copies. |

## Dependencies

- [record](../record) supplies the pressing, its admin cap and record issuance.
- [release_license](../release_license) supplies the release's authorization.
- The tests also use [record_sale](../record_sale), `miso_music` and `bps`. The Git
  revisions for the two external packages are pinned in [Move.toml](Move.toml).

## Integrator notes

```move
use record_delivery::delivery::{Self, Witness};

pressing.authorize_issuance<Witness>(&cap);
delivery::deliver(&mut pressing, &cap, &license, recipient);
pressing.revoke_issuance<Witness>(&cap);
```

- Only this module constructs `Witness`. Keep the cap private. A reference to the cap
  authorizes issuance, so sharing or freezing the cap makes that authority public.
  Use immutable issuance method packages to preserve the reviewed witness rules.
- Revocation stops new deliveries until a cap holder authorizes the witness again.
  It leaves issued Records and other issuance methods unchanged.
- Verify the destination before signing. The sender pays no purchase price. Gas and
  object storage still apply. The delivery event records the initial recipient.
  Use object changes to follow later ownership.
- When replacing legacy purchases, reconcile by legacy Record ID and confirmed
  delivery before retrying. Keep other issuance methods closed while preserving original
  numbering. Direct delivery does not enforce one delivery per purchase.
- Run `make verify` for the tests and the external witness privacy check.
