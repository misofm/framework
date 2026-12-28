// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module record_access::record_access_tests;

use bps::bps;
use miso_music::{recording, release};
use record::{pressing, record::{Self, Record}};
use record_access::record_access::{
    Self,
    RecordAccess,
    RecordAccessClaimedEvent,
    RecordAccessCreatedEvent
};
use release_license::release_license;
use std::unit_test::{assert_eq, destroy};
use sui::{derived_object, event, test_scenario::{Self as ts, Scenario}};

const BUYER: address = @0xA1;
const COLLECTOR: address = @0xB2;

public struct TestIssuanceMethod() has drop;

// === Helpers ===

fun new_record(edition: u16, number: u32, ctx: &mut TxContext): (Record, ID) {
    let (mut track, track_cap) = recording::new_for_testing(object::id_from_address(@0xF1), ctx);
    let (mut rel, rel_cap) = release::new(vector[release::new_release_track(&track)], ctx);
    let release_id = object::id(&rel);
    let splits = vector[bps::new(10_000)];
    let mut license = release_license::new(&mut rel, &rel_cap, splits);
    license.authorize(&mut track, &track_cap, &rel, splits);
    destroy(track);
    destroy(track_cap);
    let (mut pressing, cap) = pressing::new_for_testing(release_id, edition, number, ctx);
    pressing.authorize_issuance<TestIssuanceMethod>(&cap);
    let mut record = record::new(&mut pressing, &license, TestIssuanceMethod());
    let mut n = 1;
    while (n < number) {
        record.destroy();
        record = record::new(&mut pressing, &license, TestIssuanceMethod());
        n = n + 1;
    };
    destroy(pressing);
    destroy(cap);
    destroy(rel);
    destroy(rel_cap);
    destroy(license);
    (record, release_id)
}

fun setup(edition: u16, number: u32): (Scenario, ID, ID) {
    let mut scenario = ts::begin(BUYER);
    let (record, release_id) = new_record(edition, number, scenario.ctx());
    let record = record_access::new(record, scenario.ctx());
    let record_id = object::id(&record);
    transfer::public_transfer(record, BUYER);
    (scenario, record_id, release_id)
}

fun owner_of(scenario: &mut Scenario): address {
    scenario.next_tx(BUYER);
    let access = scenario.take_shared<RecordAccess>();
    let owner = access.owner();
    ts::return_shared(access);
    owner
}

fun claimed_epoch_of(scenario: &mut Scenario): u64 {
    scenario.next_tx(BUYER);
    let access = scenario.take_shared<RecordAccess>();
    let epoch = access.claimed_epoch();
    ts::return_shared(access);
    epoch
}

fun claim(scenario: &mut Scenario, sender: address, record_id: ID) {
    scenario.next_tx(sender);
    let mut access = scenario.take_shared<RecordAccess>();
    let record = scenario.take_from_sender_by_id<Record>(record_id);
    let record = record_access::claim(&mut access, record, scenario.ctx());
    scenario.return_to_sender(record);
    ts::return_shared(access);
}

// === Creation ===

#[test]
fun new_shares_a_derived_access_owned_by_the_creator() {
    let (mut scenario, record_id, expected_release_id) = setup(2, 3);
    let events = event::events_by_type<RecordAccessCreatedEvent>();
    assert_eq!(events.length(), 1);
    let (access_id, event_record_id, release_id, edition, number, owner, claimed_epoch) =
        record_access::record_access_created_fields_for_testing(&events[0]);
    assert_eq!(event_record_id, record_id);
    assert_eq!(release_id, expected_release_id);
    assert_eq!(edition, 2);
    assert_eq!(number, 3);
    assert_eq!(owner, BUYER);
    assert_eq!(claimed_epoch, 0);
    assert_eq!(access_id.to_address(), record_access::derive_address(record_id));
    scenario.next_tx(BUYER);
    let access = scenario.take_shared<RecordAccess>();
    assert_eq!(object::id(&access), access_id);
    assert_eq!(access.release_id(), expected_release_id);
    assert_eq!(access.edition(), 2);
    assert_eq!(access.number(), 3);
    assert_eq!(access.owner(), BUYER);
    assert_eq!(access.claimed_epoch(), 0);
    ts::return_shared(access);
    scenario.end();
}

#[test, expected_failure(abort_code = derived_object::EObjectAlreadyExists)]
fun a_second_access_for_the_same_record_aborts() {
    let (mut scenario, record_id, _) = setup(1, 1);
    scenario.next_tx(BUYER);
    let record = scenario.take_from_sender_by_id<Record>(record_id);
    let _record = record_access::new(record, scenario.ctx());
    abort
}

// === Claims ===

#[test]
fun a_new_owner_claims_access() {
    let (mut scenario, record_id, _) = setup(1, 1);
    scenario.next_tx(BUYER);
    let record = scenario.take_from_sender_by_id<Record>(record_id);
    transfer::public_transfer(record, COLLECTOR);
    assert_eq!(owner_of(&mut scenario), BUYER);
    claim(&mut scenario, COLLECTOR, record_id);
    let events = event::events_by_type<RecordAccessClaimedEvent>();
    assert_eq!(events.length(), 1);
    let (access_id, event_record_id, owner, claimed_epoch) =
        record_access::record_access_claimed_fields_for_testing(&events[0]);
    assert_eq!(access_id.to_address(), record_access::derive_address(record_id));
    assert_eq!(event_record_id, record_id);
    assert_eq!(owner, COLLECTOR);
    assert_eq!(claimed_epoch, 0);
    assert_eq!(owner_of(&mut scenario), COLLECTOR);
    scenario.end();
}

#[test]
fun a_claim_by_the_current_owner_in_the_same_epoch_emits_nothing() {
    let (mut scenario, record_id, _) = setup(1, 1);
    claim(&mut scenario, BUYER, record_id);
    assert_eq!(event::events_by_type<RecordAccessClaimedEvent>().length(), 0);
    scenario.end();
}

#[test]
fun same_owner_renews_claimed_epoch_in_a_new_epoch() {
    let (mut scenario, record_id, _) = setup(1, 1);
    assert_eq!(claimed_epoch_of(&mut scenario), 0);
    scenario.next_epoch(BUYER);
    let mut access = scenario.take_shared<RecordAccess>();
    let record = scenario.take_from_sender_by_id<Record>(record_id);
    let record = record_access::claim(&mut access, record, scenario.ctx());
    assert_eq!(access.owner(), BUYER);
    assert_eq!(access.claimed_epoch(), 1);
    scenario.return_to_sender(record);
    ts::return_shared(access);
    let events = event::events_by_type<RecordAccessClaimedEvent>();
    assert_eq!(events.length(), 1);
    let (access_id, event_record_id, owner, claimed_epoch) =
        record_access::record_access_claimed_fields_for_testing(&events[0]);
    assert_eq!(access_id.to_address(), record_access::derive_address(record_id));
    assert_eq!(event_record_id, record_id);
    assert_eq!(owner, BUYER);
    assert_eq!(claimed_epoch, 1);
    // Claiming again in epoch 1 is a silent no-op.
    claim(&mut scenario, BUYER, record_id);
    assert_eq!(event::events_by_type<RecordAccessClaimedEvent>().length(), 0);
    scenario.end();
}

#[test, expected_failure(abort_code = record_access::EWrongRecord)]
fun a_claim_with_another_record_aborts() {
    let (mut scenario, _, _) = setup(1, 1);
    scenario.next_tx(COLLECTOR);
    let mut access = scenario.take_shared<RecordAccess>();
    let (mut other, _) = new_record(1, 1, scenario.ctx());
    other = record_access::claim(&mut access, other, scenario.ctx());
    abort
}
