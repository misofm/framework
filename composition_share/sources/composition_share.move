// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module composition_share::composition_share;

use miso_music::composition::{Composition, CompositionAdminCap};
use share::{issuance::{Self, Issuance}, share::Share};
use sui::event::emit;

// === Constants ===

const SUPPLY: u64 = 100_000_000_000_000;
const DECIMALS: u8 = 6;

// === Events ===

public struct CompositionSharesIssuedEvent has copy, drop {
    composition_id: ID,
    issuance_id: ID,
    supply: u64,
    decimals: u8,
}

// === View Functions ===

public fun supply(): u64 {
    SUPPLY
}

public fun decimals(): u8 {
    DECIMALS
}

public fun is_issuance(issuance: &Issuance, composition_id: ID): bool {
    issuance.parent_id() == composition_id
        && issuance.supply() == SUPPLY
        && issuance.decimals() == DECIMALS
}

// === Admin Functions ===

public fun issue(composition: &mut Composition, cap: &CompositionAdminCap): (Issuance, Share) {
    let composition_id = object::id(composition);
    let (issuance, shares) = issuance::new(composition.uid_mut(cap), SUPPLY, DECIMALS);
    emit(CompositionSharesIssuedEvent {
        composition_id,
        issuance_id: object::id(&issuance),
        supply: SUPPLY,
        decimals: DECIMALS,
    });
    (issuance, shares)
}

// === Test Functions ===

#[test_only]
public fun composition_shares_issued_fields_for_testing(
    event: &CompositionSharesIssuedEvent,
): (ID, ID, u64, u8) {
    (event.composition_id, event.issuance_id, event.supply, event.decimals)
}
