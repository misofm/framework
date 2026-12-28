// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module record_delivery::delivery;

use sui::event::emit;
use record::{pressing::{Pressing, PressingAdminCap}, record};
use release_license::release_license::ReleaseLicense;

// === Errors ===

const EWrongPressingCap: u64 = 0;

// === Structs ===

public struct Witness() has drop;

// === Events ===

public struct RecordDeliveredEvent has copy, drop {
    pressing_id: ID,
    record_id: ID,
    recipient: address,
}

// === Admin Functions ===

public fun deliver(
    pressing: &mut Pressing,
    cap: &PressingAdminCap,
    license: &ReleaseLicense,
    recipient: address,
) {
    let pressing_id = object::id(pressing);
    assert!(cap.pressing_admin_cap_pressing_id() == pressing_id, EWrongPressingCap);
    let minted = record::new(pressing, license, Witness());
    emit(RecordDeliveredEvent { pressing_id, record_id: object::id(&minted), recipient });
    transfer::public_transfer(minted, recipient);
}

// === Test Functions ===

#[test_only]
public fun delivered_fields_for_testing(event: &RecordDeliveredEvent): (ID, ID, address) {
    (event.pressing_id, event.record_id, event.recipient)
}
