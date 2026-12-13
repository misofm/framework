# functional_checks

This test-only package exercises the framework across package boundaries.
It has no production modules, persistent state or public API. Exclude it from publication.

## Tests

Run `sui move test -e testnet --warnings-are-errors` in this directory.

| File | Behavior checked |
|---|---|
| `tests/checks.move` | All 25 Party link platforms retain their order and payloads. |
| `tests/checks.move` | Editing a Party or work preserves independent credits, genres and metadata. |
| `tests/checks.move` | Track data and cover overrides follow the release order. |
| `tests/checks.move` | PCM duration uses samples per channel and rounds down to milliseconds. |
| `tests/purchases.move` | A purchased Record retains its identity through Party and Player inboxes, storage, borrowing and withdrawal. |

## Dependencies

The [manifest](Move.toml) resolves framework packages by local path and pins
the music, party, language code and basis point dependencies by commit.
The tests use simulated transactions and test balances. They do not exercise
funded accumulator settlement on a live network.
