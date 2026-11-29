module witness_pack_probe::probe;

use record_sale_allowance::witness::Witness;

public fun forge(): Witness {
    Witness()
}
