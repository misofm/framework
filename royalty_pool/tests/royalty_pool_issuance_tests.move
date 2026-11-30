// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module royalty_pool::royalty_pool_issuance_tests;

use composition_share::composition_share;
use miso_music::{composition, recording};
use recording_share::recording_share;
use royalty_pool::{royalty_pool::{Self, RoyaltyPool, RoyaltyPoolCreatedEvent}, royalty_pool_stake};
use share::issuance;
use std::unit_test::{assert_eq, destroy};
use sui::{accumulator::{Self, AccumulatorRoot}, balance, event, test_scenario::{Self, Scenario}};

const ALICE: address = @0xA1;

public struct USD() has drop;

fun begin(): Scenario {
    let mut scenario = test_scenario::begin(@0x0);
    accumulator::create_for_testing(scenario.ctx());
    scenario.next_tx(ALICE);
    scenario
}

// === Canonical pool creation and end-to-end stake ===

#[test]
fun canonical_recording_pool_flow_and_views() {
    let mut scenario = begin();
    let (comp, comp_cap) = composition::new(scenario.ctx());
    let (mut rec, rec_cap) = recording::new(&comp, scenario.ctx());
    let rec_id = object::id(&rec);
    let (issuance, mut shares) = recording_share::issue(&mut rec, &rec_cap);
    let issuance_id = object::id(&issuance);
    let mut pool = royalty_pool::new_for_recording<USD>(&mut rec, &rec_cap, &issuance);
    let pool_id = object::id(&pool);
    assert_eq!(pool.work_id(), rec_id);
    assert_eq!(pool.issuance_id(), issuance_id);
    let created = event::events_by_type<RoyaltyPoolCreatedEvent<USD>>();
    assert_eq!(created.length(), 1);
    let (
        ev_pool_id,
        ev_work_id,
        ev_issuance_id,
    ) = royalty_pool::royalty_pool_created_fields_for_testing(&created[0]);
    assert_eq!(ev_pool_id, pool_id);
    assert_eq!(ev_work_id, rec_id);
    assert_eq!(ev_issuance_id, issuance_id);
    let mut s1 = royalty_pool_stake::new(shares.split(25_000_000_000_000), scenario.ctx());
    let mut s2 = royalty_pool_stake::new(shares, scenario.ctx());
    assert_eq!(s1.issuance_id(), issuance_id);
    let root = scenario.take_shared<AccumulatorRoot>();
    pool.register_stake(&mut s1, &root);
    pool.register_stake(&mut s2, &root);
    pool.deposit(balance::create_for_testing<USD>(1_000));
    let p1 = pool.claim_royalties(&mut s1);
    let p2 = pool.claim_royalties(&mut s2);
    assert_eq!(p1.value(), 250);
    assert_eq!(p2.value(), 750);
    test_scenario::return_shared(root);
    issuance.freeze();
    pool.share();
    destroy(p1);
    destroy(p2);
    destroy(s1);
    destroy(s2);
    destroy(rec);
    destroy(rec_cap);
    destroy(comp);
    destroy(comp_cap);
    scenario.end();
}

#[test]
fun canonical_composition_pool_views() {
    let mut scenario = begin();
    let (mut comp, comp_cap) = composition::new(scenario.ctx());
    let comp_id = object::id(&comp);
    let (issuance, shares) = composition_share::issue(&mut comp, &comp_cap);
    let issuance_id = object::id(&issuance);
    let pool = royalty_pool::new_for_composition<USD>(&mut comp, &comp_cap, &issuance);
    assert_eq!(pool.work_id(), comp_id);
    assert_eq!(pool.issuance_id(), issuance_id);
    issuance.freeze();
    pool.share();
    destroy(shares);
    destroy(comp);
    destroy(comp_cap);
    scenario.end();
}

// === Issuance & cap security invariants ===

#[test, expected_failure(abort_code = royalty_pool::EWrongIssuance)]
fun register_stake_of_another_issuance_aborts() {
    let mut scenario = begin();
    let (comp, comp_cap) = composition::new(scenario.ctx());
    let (mut rec_a, cap_a) = recording::new(&comp, scenario.ctx());
    let (mut rec_b, cap_b) = recording::new(&comp, scenario.ctx());
    let (issuance_a, shares_a) = recording_share::issue(&mut rec_a, &cap_a);
    let (issuance_b, shares_b) = recording_share::issue(&mut rec_b, &cap_b);
    let mut pool_a = royalty_pool::new_for_recording<USD>(&mut rec_a, &cap_a, &issuance_a);
    let mut stake_b = royalty_pool_stake::new(shares_b, scenario.ctx());
    let root = scenario.take_shared<AccumulatorRoot>();
    pool_a.register_stake(&mut stake_b, &root);
    test_scenario::return_shared(root);
    destroy(pool_a);
    destroy(stake_b);
    destroy(issuance_a);
    destroy(shares_a);
    destroy(issuance_b);
    destroy(rec_a);
    destroy(cap_a);
    destroy(rec_b);
    destroy(cap_b);
    destroy(comp);
    destroy(comp_cap);
    scenario.end();
}

#[test, expected_failure(abort_code = royalty_pool::EWrongIssuance)]
fun recording_pool_rejects_another_recordings_issuance_aborts() {
    let mut scenario = begin();
    let (comp, comp_cap) = composition::new(scenario.ctx());
    let (mut rec_a, cap_a) = recording::new(&comp, scenario.ctx());
    let (mut rec_b, cap_b) = recording::new(&comp, scenario.ctx());
    let (issuance_b, shares_b) = recording_share::issue(&mut rec_b, &cap_b);
    let pool: RoyaltyPool<USD> = royalty_pool::new_for_recording(&mut rec_a, &cap_a, &issuance_b);
    destroy(pool);
    destroy(issuance_b);
    destroy(shares_b);
    destroy(rec_a);
    destroy(cap_a);
    destroy(rec_b);
    destroy(cap_b);
    destroy(comp);
    destroy(comp_cap);
    scenario.end();
}

#[test, expected_failure(abort_code = royalty_pool::EWrongIssuance)]
fun recording_pool_rejects_off_terms_issuance_aborts() {
    let mut scenario = begin();
    let (comp, comp_cap) = composition::new(scenario.ctx());
    let (mut rec, cap) = recording::new(&comp, scenario.ctx());
    let (off_terms, shares) = issuance::new(rec.uid_mut(&cap), 1, 6);
    let pool: RoyaltyPool<USD> = royalty_pool::new_for_recording(&mut rec, &cap, &off_terms);
    destroy(pool);
    destroy(off_terms);
    destroy(shares);
    destroy(rec);
    destroy(cap);
    destroy(comp);
    destroy(comp_cap);
    scenario.end();
}

#[test, expected_failure(abort_code = recording::EUnauthorized)]
fun recording_pool_rejects_wrong_cap_aborts() {
    let mut scenario = begin();
    let (comp, comp_cap) = composition::new(scenario.ctx());
    let (mut rec_a, cap_a) = recording::new(&comp, scenario.ctx());
    let (rec_b, cap_b) = recording::new(&comp, scenario.ctx());
    let (issuance_a, shares_a) = recording_share::issue(&mut rec_a, &cap_a);
    let pool: RoyaltyPool<USD> = royalty_pool::new_for_recording(&mut rec_a, &cap_b, &issuance_a);
    destroy(pool);
    destroy(issuance_a);
    destroy(shares_a);
    destroy(rec_a);
    destroy(cap_a);
    destroy(rec_b);
    destroy(cap_b);
    destroy(comp);
    destroy(comp_cap);
    scenario.end();
}

#[test, expected_failure(abort_code = royalty_pool::EWrongIssuance)]
fun composition_pool_rejects_another_compositions_issuance_aborts() {
    let mut scenario = begin();
    let (mut comp_a, cap_a) = composition::new(scenario.ctx());
    let (mut comp_b, cap_b) = composition::new(scenario.ctx());
    let (issuance_b, shares_b) = composition_share::issue(&mut comp_b, &cap_b);
    let pool: RoyaltyPool<USD> = royalty_pool::new_for_composition(
        &mut comp_a,
        &cap_a,
        &issuance_b,
    );
    destroy(pool);
    destroy(issuance_b);
    destroy(shares_b);
    destroy(comp_a);
    destroy(cap_a);
    destroy(comp_b);
    destroy(cap_b);
    scenario.end();
}

#[test, expected_failure(abort_code = royalty_pool::EWrongIssuance)]
fun composition_pool_rejects_off_terms_issuance_aborts() {
    let mut scenario = begin();
    let (mut comp, cap) = composition::new(scenario.ctx());
    let (off_terms, shares) = issuance::new(comp.uid_mut(&cap), 1, 6);
    let pool: RoyaltyPool<USD> = royalty_pool::new_for_composition(&mut comp, &cap, &off_terms);
    destroy(pool);
    destroy(off_terms);
    destroy(shares);
    destroy(comp);
    destroy(cap);
    scenario.end();
}

#[test, expected_failure(abort_code = composition::EUnauthorized)]
fun composition_pool_rejects_wrong_cap_aborts() {
    let mut scenario = begin();
    let (mut comp_a, cap_a) = composition::new(scenario.ctx());
    let (comp_b, cap_b) = composition::new(scenario.ctx());
    let (issuance_a, shares_a) = composition_share::issue(&mut comp_a, &cap_a);
    let pool: RoyaltyPool<USD> = royalty_pool::new_for_composition(
        &mut comp_a,
        &cap_b,
        &issuance_a,
    );
    destroy(pool);
    destroy(issuance_a);
    destroy(shares_a);
    destroy(comp_a);
    destroy(cap_a);
    destroy(comp_b);
    destroy(cap_b);
    scenario.end();
}
