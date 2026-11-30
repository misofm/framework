// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module recording_share::recording_share_tests;

use miso_music::{composition, recording::{Self, Recording, RecordingAdminCap}};
use recording_share::recording_share::{Self, RecordingSharesIssuedEvent};
use share::issuance::{Self, Issuance, IssuanceCreatedEvent};
use std::unit_test::{assert_eq, destroy};
use sui::{derived_object, event, test_scenario as ts};

const ALICE: address = @0xA;
const BOB: address = @0xB;

// === Issuance ===

#[test]
fun issue_returns_canonical_issuance_and_full_supply() {
    let mut scenario = ts::begin(ALICE);
    let (composition, comp_cap) = composition::new(scenario.ctx());
    let (mut recording, cap) = recording::new(&composition, scenario.ctx());
    let recording_id = object::id(&recording);
    let (issuance, shares) = recording_share::issue(&mut recording, &cap);
    let issuance_id = object::id(&issuance);
    assert_eq!(object::id_address(&issuance), issuance::derive_address(recording_id));
    assert!(recording_share::is_issuance(&issuance, recording_id));
    assert_eq!(issuance.parent_id(), recording_id);
    assert_eq!(issuance.supply(), recording_share::supply());
    assert_eq!(issuance.decimals(), recording_share::decimals());
    assert_eq!(shares.issuance_id(), issuance_id);
    assert_eq!(shares.value(), recording_share::supply());
    assert_eq!(event::events_by_type<IssuanceCreatedEvent>().length(), 1);
    let events = event::events_by_type<RecordingSharesIssuedEvent>();
    assert_eq!(events.length(), 1);
    let (
        ev_rec_id,
        ev_issuance_id,
        ev_supply,
        ev_decimals,
    ) = recording_share::recording_shares_issued_fields_for_testing(&events[0]);
    assert_eq!(ev_rec_id, recording_id);
    assert_eq!(ev_issuance_id, issuance_id);
    assert_eq!(ev_supply, recording_share::supply());
    assert_eq!(ev_decimals, recording_share::decimals());
    issuance.freeze();
    recording.share();
    destroy(shares);
    destroy(cap);
    destroy(composition);
    destroy(comp_cap);
    scenario.next_tx(BOB);
    let frozen = scenario.take_immutable_by_id<Issuance>(issuance_id);
    assert!(recording_share::is_issuance(&frozen, recording_id));
    ts::return_immutable(frozen);
    scenario.end();
}

#[test]
fun cap_transferred_before_issuance_lets_new_holder_issue() {
    let mut scenario = ts::begin(ALICE);
    let (composition, comp_cap) = composition::new(scenario.ctx());
    let (recording, cap) = recording::new(&composition, scenario.ctx());
    let recording_id = object::id(&recording);
    recording.share();
    transfer::public_transfer(cap, BOB);
    destroy(composition);
    destroy(comp_cap);
    scenario.next_tx(BOB);
    let mut recording = scenario.take_shared_by_id<Recording>(recording_id);
    let cap = scenario.take_from_sender<RecordingAdminCap>();
    let (issuance, shares) = recording_share::issue(&mut recording, &cap);
    assert!(recording_share::is_issuance(&issuance, recording_id));
    assert_eq!(shares.value(), recording_share::supply());
    issuance.freeze();
    ts::return_shared(recording);
    scenario.return_to_sender(cap);
    destroy(shares);
    scenario.end();
}

#[test, expected_failure(abort_code = derived_object::EObjectAlreadyExists)]
fun cap_transferred_after_issuance_cannot_issue_again_aborts() {
    let mut scenario = ts::begin(ALICE);
    let (composition, comp_cap) = composition::new(scenario.ctx());
    let (mut recording, cap) = recording::new(&composition, scenario.ctx());
    let recording_id = object::id(&recording);
    let (issuance, shares) = recording_share::issue(&mut recording, &cap);
    issuance.freeze();
    recording.share();
    transfer::public_transfer(cap, BOB);
    destroy(shares);
    destroy(composition);
    destroy(comp_cap);
    scenario.next_tx(BOB);
    let mut recording = scenario.take_shared_by_id<Recording>(recording_id);
    let cap = scenario.take_from_sender<RecordingAdminCap>();
    let (second, second_shares) = recording_share::issue(&mut recording, &cap);
    destroy(second);
    destroy(second_shares);
    ts::return_shared(recording);
    scenario.return_to_sender(cap);
    scenario.end();
}

#[test, expected_failure(abort_code = derived_object::EObjectAlreadyExists)]
fun second_issue_aborts() {
    let ctx = &mut tx_context::dummy();
    let (composition, comp_cap) = composition::new(ctx);
    let (mut recording, cap) = recording::new(&composition, ctx);
    let (first, first_shares) = recording_share::issue(&mut recording, &cap);
    let (second, second_shares) = recording_share::issue(&mut recording, &cap);
    destroy(first);
    destroy(first_shares);
    destroy(second);
    destroy(second_shares);
    destroy(recording);
    destroy(cap);
    destroy(composition);
    destroy(comp_cap);
}

#[test, expected_failure(abort_code = recording::EUnauthorized)]
fun wrong_cap_aborts() {
    let ctx = &mut tx_context::dummy();
    let (composition, comp_cap) = composition::new(ctx);
    let (mut recording, cap) = recording::new(&composition, ctx);
    let (other, other_cap) = recording::new(&composition, ctx);
    let (issuance, shares) = recording_share::issue(&mut recording, &other_cap);
    destroy(issuance);
    destroy(shares);
    destroy(recording);
    destroy(cap);
    destroy(other);
    destroy(other_cap);
    destroy(composition);
    destroy(comp_cap);
}

// === Views ===

#[test]
fun is_issuance_rejects_other_work_and_off_terms() {
    let ctx = &mut tx_context::dummy();
    let (composition, comp_cap) = composition::new(ctx);
    let (mut rec_a, cap_a) = recording::new(&composition, ctx);
    let (mut rec_b, cap_b) = recording::new(&composition, ctx);
    let (mut rec_c, cap_c) = recording::new(&composition, ctx);
    let (issuance_a, shares_a) = recording_share::issue(&mut rec_a, &cap_a);
    let (wrong_supply, shares_b) = issuance::new(
        rec_b.uid_mut(&cap_b),
        recording_share::supply() - 1,
        recording_share::decimals(),
    );
    let (wrong_decimals, shares_c) = issuance::new(
        rec_c.uid_mut(&cap_c),
        recording_share::supply(),
        recording_share::decimals() + 1,
    );
    assert!(recording_share::is_issuance(&issuance_a, object::id(&rec_a)));
    assert!(!recording_share::is_issuance(&issuance_a, object::id(&rec_b)));
    assert!(!recording_share::is_issuance(&wrong_supply, object::id(&rec_b)));
    assert!(!recording_share::is_issuance(&wrong_decimals, object::id(&rec_c)));
    destroy(issuance_a);
    destroy(shares_a);
    destroy(wrong_supply);
    destroy(shares_b);
    destroy(wrong_decimals);
    destroy(shares_c);
    destroy(rec_a);
    destroy(cap_a);
    destroy(rec_b);
    destroy(cap_b);
    destroy(rec_c);
    destroy(cap_c);
    destroy(composition);
    destroy(comp_cap);
}
