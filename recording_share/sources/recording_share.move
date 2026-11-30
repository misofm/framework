// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module recording_share::recording_share;

use miso_music::recording::{Recording, RecordingAdminCap};
use share::{issuance::{Self, Issuance}, share::Share};
use sui::event::emit;

// === Constants ===

const SUPPLY: u64 = 100_000_000_000_000;
const DECIMALS: u8 = 6;

// === Events ===

public struct RecordingSharesIssuedEvent has copy, drop {
    recording_id: ID,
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

public fun is_issuance(issuance: &Issuance, recording_id: ID): bool {
    issuance.parent_id() == recording_id
        && issuance.supply() == SUPPLY
        && issuance.decimals() == DECIMALS
}

// === Admin Functions ===

public fun issue(recording: &mut Recording, cap: &RecordingAdminCap): (Issuance, Share) {
    let recording_id = object::id(recording);
    let (issuance, shares) = issuance::new(recording.uid_mut(cap), SUPPLY, DECIMALS);
    emit(RecordingSharesIssuedEvent {
        recording_id,
        issuance_id: object::id(&issuance),
        supply: SUPPLY,
        decimals: DECIMALS,
    });
    (issuance, shares)
}

// === Test Functions ===

#[test_only]
public fun recording_shares_issued_fields_for_testing(
    event: &RecordingSharesIssuedEvent,
): (ID, ID, u64, u8) {
    (event.recording_id, event.issuance_id, event.supply, event.decimals)
}
