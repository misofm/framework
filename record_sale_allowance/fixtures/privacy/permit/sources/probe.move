module witness_permit_probe::probe;

use record_sale_allowance::witness::{Self, Witness};
use std::internal::Permit;

public fun forge(): Permit<Witness> {
    witness::permit()
}
