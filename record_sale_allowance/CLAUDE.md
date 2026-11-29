# Agent guidance

## Project structure

- `sources/` — production Sui Move modules.
- `tests/` — Move unit tests.
- `fixtures/privacy/` — standalone packages that must fail to compile.
- `scripts/check-witness-privacy.sh` — validates the expected privacy failures.

## Project rules

- Follow the repository's `AGENTS.md`.
- Keep `record_sale_allowance::witness::Witness` drop-only, with no constructor.
  Its `Permit` comes only from the package-visible `witness::permit`, used only
  by `issue` and `purchase`.
- Keep `purchase` the only way to spend an allowance bound to `Witness`. Never
  add a function that returns its `Balance`, or that spends outside
  `record_sale::sale::purchase`.
- Keep the Record's transfer inside `purchase`, so the event's recipient is the
  real one.
- Run `make verify` after changes.
