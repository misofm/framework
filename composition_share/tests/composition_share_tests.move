// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module composition_share::composition_share_tests;

use composition_share::composition_share::{Self, CompositionSharesIssuedEvent};
use miso_music::composition::{Self, Composition, CompositionAdminCap};
use share::issuance::{Self, Issuance, IssuanceCreatedEvent};
use std::unit_test::{assert_eq, destroy};
use sui::{derived_object, event, test_scenario as ts};

const ALICE: address = @0xA;
const BOB: address = @0xB;

// === Issuance ===

#[test]
fun issue_returns_canonical_issuance_and_full_supply() {
    let mut scenario = ts::begin(ALICE);
    let (mut composition, cap) = composition::new(scenario.ctx());
    let composition_id = object::id(&composition);
    let (issuance, shares) = composition_share::issue(&mut composition, &cap);
    let issuance_id = object::id(&issuance);
    assert_eq!(object::id_address(&issuance), issuance::derive_address(composition_id));
    assert!(composition_share::is_issuance(&issuance, composition_id));
    assert_eq!(issuance.parent_id(), composition_id);
    assert_eq!(issuance.supply(), composition_share::supply());
    assert_eq!(issuance.decimals(), composition_share::decimals());
    assert_eq!(shares.issuance_id(), issuance_id);
    assert_eq!(shares.value(), composition_share::supply());
    assert_eq!(event::events_by_type<IssuanceCreatedEvent>().length(), 1);
    let events = event::events_by_type<CompositionSharesIssuedEvent>();
    assert_eq!(events.length(), 1);
    let (
        ev_comp_id,
        ev_issuance_id,
        ev_supply,
        ev_decimals,
    ) = composition_share::composition_shares_issued_fields_for_testing(&events[0]);
    assert_eq!(ev_comp_id, composition_id);
    assert_eq!(ev_issuance_id, issuance_id);
    assert_eq!(ev_supply, composition_share::supply());
    assert_eq!(ev_decimals, composition_share::decimals());
    issuance.freeze();
    composition.share();
    destroy(shares);
    destroy(cap);
    scenario.next_tx(BOB);
    let frozen = scenario.take_immutable_by_id<Issuance>(issuance_id);
    assert!(composition_share::is_issuance(&frozen, composition_id));
    ts::return_immutable(frozen);
    scenario.end();
}

#[test]
fun cap_transferred_before_issuance_lets_new_holder_issue() {
    let mut scenario = ts::begin(ALICE);
    let (composition, cap) = composition::new(scenario.ctx());
    let composition_id = object::id(&composition);
    composition.share();
    transfer::public_transfer(cap, BOB);
    scenario.next_tx(BOB);
    let mut composition = scenario.take_shared_by_id<Composition>(composition_id);
    let cap = scenario.take_from_sender<CompositionAdminCap>();
    let (issuance, shares) = composition_share::issue(&mut composition, &cap);
    assert!(composition_share::is_issuance(&issuance, composition_id));
    assert_eq!(shares.value(), composition_share::supply());
    issuance.freeze();
    ts::return_shared(composition);
    scenario.return_to_sender(cap);
    destroy(shares);
    scenario.end();
}

#[test, expected_failure(abort_code = derived_object::EObjectAlreadyExists)]
fun cap_transferred_after_issuance_cannot_issue_again_aborts() {
    let mut scenario = ts::begin(ALICE);
    let (mut composition, cap) = composition::new(scenario.ctx());
    let composition_id = object::id(&composition);
    let (issuance, shares) = composition_share::issue(&mut composition, &cap);
    issuance.freeze();
    composition.share();
    transfer::public_transfer(cap, BOB);
    destroy(shares);
    scenario.next_tx(BOB);
    let mut composition = scenario.take_shared_by_id<Composition>(composition_id);
    let cap = scenario.take_from_sender<CompositionAdminCap>();
    let (second, second_shares) = composition_share::issue(&mut composition, &cap);
    destroy(second);
    destroy(second_shares);
    ts::return_shared(composition);
    scenario.return_to_sender(cap);
    scenario.end();
}

#[test, expected_failure(abort_code = derived_object::EObjectAlreadyExists)]
fun second_issue_aborts() {
    let ctx = &mut tx_context::dummy();
    let (mut composition, cap) = composition::new(ctx);
    let (first, first_shares) = composition_share::issue(&mut composition, &cap);
    let (second, second_shares) = composition_share::issue(&mut composition, &cap);
    destroy(first);
    destroy(first_shares);
    destroy(second);
    destroy(second_shares);
    destroy(composition);
    destroy(cap);
}

#[test, expected_failure(abort_code = composition::EUnauthorized)]
fun wrong_cap_aborts() {
    let ctx = &mut tx_context::dummy();
    let (mut composition, cap) = composition::new(ctx);
    let (other, other_cap) = composition::new(ctx);
    let (issuance, shares) = composition_share::issue(&mut composition, &other_cap);
    destroy(issuance);
    destroy(shares);
    destroy(composition);
    destroy(cap);
    destroy(other);
    destroy(other_cap);
}

// === Views ===

#[test]
fun is_issuance_rejects_other_work_and_off_terms() {
    let ctx = &mut tx_context::dummy();
    let (mut comp_a, cap_a) = composition::new(ctx);
    let (mut comp_b, cap_b) = composition::new(ctx);
    let (mut comp_c, cap_c) = composition::new(ctx);
    let (issuance_a, shares_a) = composition_share::issue(&mut comp_a, &cap_a);
    let (wrong_supply, shares_b) = issuance::new(
        comp_b.uid_mut(&cap_b),
        composition_share::supply() - 1,
        composition_share::decimals(),
    );
    let (wrong_decimals, shares_c) = issuance::new(
        comp_c.uid_mut(&cap_c),
        composition_share::supply(),
        composition_share::decimals() + 1,
    );
    assert!(composition_share::is_issuance(&issuance_a, object::id(&comp_a)));
    assert!(!composition_share::is_issuance(&issuance_a, object::id(&comp_b)));
    assert!(!composition_share::is_issuance(&wrong_supply, object::id(&comp_b)));
    assert!(!composition_share::is_issuance(&wrong_decimals, object::id(&comp_c)));
    destroy(issuance_a);
    destroy(shares_a);
    destroy(wrong_supply);
    destroy(shares_b);
    destroy(wrong_decimals);
    destroy(shares_c);
    destroy(comp_a);
    destroy(cap_a);
    destroy(comp_b);
    destroy(cap_b);
    destroy(comp_c);
    destroy(cap_c);
}
