// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module delivery_witness_pack_probe::probe;

use record_delivery::delivery::Witness;

public fun forge(): Witness {
    Witness()
}
