module witness_internal_probe::probe;

use record_sale_allowance::witness::Witness;
use std::internal::{Self, Permit};

public fun forge(): Permit<Witness> {
    internal::permit<Witness>()
}
