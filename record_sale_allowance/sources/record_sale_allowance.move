// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module record_sale_allowance::record_sale_allowance;

use miso_music::release::Release;
use record::pressing::Pressing;
use record_sale::sale;
use record_sale_allowance::witness::{Self, Witness};
use release_license::release_license::ReleaseLicense;
use sui::{
    allowance::{Self, Allowance, AllowanceProposal, AllowanceWithdrawal},
    balance::Balance,
    clock,
    event::emit
};

// === Errors ===

const EReferenceTooLong: u64 = 0;

// === Constants ===

const MAX_REFERENCE_LENGTH: u64 = 32;

// === Events ===

public struct RecordPurchasedEvent<phantom Currency> has copy, drop {
    allowance_id: ID,
    record_id: ID,
    pressing_id: ID,
    recipient: address,
    price: u64,
    reference: vector<u8>,
}

// === Public Functions ===

public fun issue<Currency>(proposal: AllowanceProposal<Balance<Currency>>, ctx: &mut TxContext) {
    allowance::issue<Balance<Currency>, Witness>(
        proposal,
        allowance::settings_permit(witness::permit()),
        ctx,
    );
}

public fun purchase<Currency>(
    allowance: &mut Allowance<Balance<Currency>>,
    pressing: &mut Pressing,
    release: &Release,
    license: &ReleaseLicense,
    withdrawal: AllowanceWithdrawal<Balance<Currency>>,
    recipient: address,
    reference: vector<u8>,
    ctx: &mut TxContext,
) {
    assert!(reference.length() <= MAX_REFERENCE_LENGTH, EReferenceTooLong);
    let payment = allowance.app_balance_spend<Currency, Witness>(
        allowance::spend_permit(witness::permit()),
        withdrawal,
        clock::borrow(),
        ctx,
    );
    let price = payment.value();
    let record = sale::purchase(pressing, release, license, payment);
    emit(RecordPurchasedEvent<Currency> {
        allowance_id: object::id(allowance),
        record_id: object::id(&record),
        pressing_id: object::id(pressing),
        recipient,
        price,
        reference,
    });
    transfer::public_transfer(record, recipient);
}

// === Test Functions ===

#[test_only]
public fun record_purchased_fields_for_testing<Currency>(
    event: &RecordPurchasedEvent<Currency>,
): (ID, ID, ID, address, u64, vector<u8>) {
    (
        event.allowance_id,
        event.record_id,
        event.pressing_id,
        event.recipient,
        event.price,
        event.reference,
    )
}
