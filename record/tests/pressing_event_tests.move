// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module record::pressing_event_tests;

use bps::bps;
use miso_music::release::{Self, Release, ReleaseAdminCap};
use record::{pressing::{Self, Pressing}, record::{Self, Record}};
use release_license::release_license::{Self, ReleaseLicense};
use std::{bcs, unit_test::{assert_eq, destroy}};
use sui::{event, test_scenario as ts};

public struct Distributor() has drop;
public struct OtherDistributor() has drop;

fun id(a: address): ID {
    object::id_from_address(a)
}

fun release(ctx: &mut TxContext): (Release, ReleaseAdminCap) {
    release::new_for_testing(vector[], ctx)
}

fun licensed(ctx: &mut TxContext): (Release, ReleaseAdminCap, ReleaseLicense) {
    let (mut rel, rel_cap) = release::new_for_testing(vector[id(@0xF1)], ctx);
    let mut license = release_license::new(&mut rel, &rel_cap, vector[bps::new(10_000)]);
    license.approve_distributor<Distributor>(&rel_cap);
    license.approve_distributor<OtherDistributor>(&rel_cap);
    (rel, rel_cap, license)
}

fun new_record(p: &mut Pressing): Record {
    record::new(p, Distributor())
}

#[test]
fun creation_event_identifies_the_new_edition() {
    let mut c = tx_context::new_from_hint(@0xA, 0, 0, 0, 0);
    let (mut rel, rel_cap) = release(&mut c);
    let rel_id = object::id(&rel);
    let (p, p_cap) = pressing::new(&mut rel, &rel_cap, 1, 12);
    let mut events = event::events_by_type<pressing::PressingCreatedEvent>();
    assert_eq!(events.length(), 1);
    let (pid, cap_id, rid, edition, max) = pressing::pressing_created_fields_for_testing(
        &events.pop_back(),
    );
    assert_eq!(pid, object::id(&p));
    assert_eq!(cap_id, object::id(&p_cap));
    assert_eq!(rid, rel_id);
    assert_eq!(edition, 1);
    assert_eq!(max, 12);
    assert_eq!(object::id_address(&p_cap), pressing::derive_admin_cap_address(&p));
    assert_eq!(p.supply(), 0);
    destroy(p);
    destroy(p_cap);
    destroy(rel);
    destroy(rel_cap);
}

#[test]
fun sharing_is_silent_and_preserves_config_and_supply() {
    let mut scenario = ts::begin(@0xA);
    let (rel, rel_cap, license) = licensed(scenario.ctx());
    let rel_id = object::id(&rel);
    let (mut p, cap) = pressing::new_for_testing(rel_id, 2, 100, scenario.ctx());
    let p_id = object::id(&p);
    p.authorize_distributor<Distributor>(&cap, &license);
    let r = new_record(&mut p);
    r.destroy();
    let event_count = event::num_events();
    p.share();
    assert_eq!(event::num_events(), event_count);
    destroy(cap);
    destroy(rel);
    destroy(rel_cap);
    destroy(license);
    scenario.next_tx(@0xB);
    let p = scenario.take_shared<Pressing>();
    assert_eq!(object::id(&p), p_id);
    assert_eq!(p.release_id(), rel_id);
    assert_eq!(p.edition(), 2);
    assert_eq!(p.supply(), 1);
    assert_eq!(p.max_supply(), 100);
    assert!(p.is_distributor_authorized<Distributor>());
    ts::return_shared(p);
    scenario.end();
}

#[test, expected_failure(abort_code = pressing::EDistributorAlreadyAuthorized)]
fun authorizing_a_distributor_twice_aborts() {
    let mut c = tx_context::dummy();
    let (rel, _rel_cap, license) = licensed(&mut c);
    let (mut p, cap) = pressing::new_for_testing(object::id(&rel), 1, 100, &mut c);
    p.authorize_distributor<Distributor>(&cap, &license);
    p.authorize_distributor<Distributor>(&cap, &license);
    abort
}

#[test]
fun distributor_events_capture_only_real_changes() {
    let mut c = tx_context::dummy();
    let (rel, rel_cap, license) = licensed(&mut c);
    let (mut p, cap) = pressing::new_for_testing(object::id(&rel), 1, 100, &mut c);
    p.authorize_distributor<Distributor>(&cap, &license);
    p.revoke_distributor<Distributor>(&cap);
    let a = event::events_by_type<pressing::PressingDistributorAuthorizedEvent<Distributor>>();
    let r = event::events_by_type<pressing::PressingDistributorRevokedEvent<Distributor>>();
    assert_eq!(a.length(), 1);
    assert_eq!(r.length(), 1);
    assert_eq!(pressing::pressing_distributor_authorized_fields_for_testing(&a[0]), object::id(&p));
    assert_eq!(pressing::pressing_distributor_revoked_fields_for_testing(&r[0]), object::id(&p));
    destroy(p);
    destroy(cap);
    destroy(rel);
    destroy(rel_cap);
    destroy(license);
}

#[test, expected_failure(abort_code = pressing::EDistributorNotAuthorized)]
fun revoking_a_distributor_that_is_not_authorized_aborts() {
    let mut c = tx_context::dummy();
    let (mut p, cap) = pressing::new_for_testing(id(@0xBEEF), 1, 100, &mut c);
    p.revoke_distributor<Distributor>(&cap);
    destroy(p);
    destroy(cap);
}

#[test]
fun view_and_uid_borrows_are_event_silent() {
    let mut c = tx_context::dummy();
    let (rel, rel_cap, license) = licensed(&mut c);
    let (mut p, cap) = pressing::new_for_testing(object::id(&rel), 1, 100, &mut c);
    p.authorize_distributor<Distributor>(&cap, &license);
    let r = new_record(&mut p);
    let _ = p.release_id();
    let _ = p.edition();
    let _ = p.supply();
    let _ = p.max_supply();
    let _ = p.distributors();
    let _ = p.uid();
    let _ = r.release_id();
    let _ = r.pressing_id();
    let _ = r.edition();
    let _ = r.number();
    let _ = r.uid();
    let created = event::events_by_type<record::RecordCreatedEvent<Distributor>>();
    assert_eq!(created.length(), 1);
    r.destroy();
    destroy(p);
    destroy(cap);
    destroy(rel);
    destroy(rel_cap);
    destroy(license);
}

#[test]
fun created_event_is_separated_by_distributor_type() {
    let mut c = tx_context::new_from_hint(@0xA, 0, 0, 0, 0);
    let (rel, rel_cap, license) = licensed(&mut c);
    let (mut p, cap) = pressing::new_for_testing(object::id(&rel), 1, 100, &mut c);
    p.authorize_distributor<Distributor>(&cap, &license);
    p.authorize_distributor<OtherDistributor>(&cap, &license);
    let first = new_record(&mut p);
    let second = record::new(&mut p, OtherDistributor());
    let mut first_events = event::events_by_type<record::RecordCreatedEvent<Distributor>>();
    let mut second_events = event::events_by_type<record::RecordCreatedEvent<OtherDistributor>>();
    assert_eq!(first_events.length(), 1);
    assert_eq!(second_events.length(), 1);
    let (record_id, _, _, _, number) = record::record_created_fields_for_testing(
        &first_events.pop_back(),
    );
    assert_eq!(record_id, object::id(&first));
    assert_eq!(number, 1);
    let (record_id, _, _, _, number) = record::record_created_fields_for_testing(
        &second_events.pop_back(),
    );
    assert_eq!(record_id, object::id(&second));
    assert_eq!(number, 2);
    first.destroy();
    second.destroy();
    destroy(p);
    destroy(cap);
    destroy(rel);
    destroy(rel_cap);
    destroy(license);
}

#[test]
fun capped_supply_is_lifetime_supply_after_destruction() {
    let mut c = tx_context::dummy();
    let (rel, rel_cap, license) = licensed(&mut c);
    let (mut p, cap) = pressing::new_for_testing(object::id(&rel), 1, 2, &mut c);
    p.authorize_distributor<Distributor>(&cap, &license);
    let first = new_record(&mut p);
    first.destroy();
    let second = new_record(&mut p);
    assert_eq!(p.supply(), 2);
    assert_eq!(second.number(), 2);
    let events = event::events_by_type<record::RecordCreatedEvent<Distributor>>();
    assert_eq!(events.length(), 2);
    let (_, _, _, _, number) = record::record_created_fields_for_testing(&events[1]);
    assert_eq!(number, 2);
    second.destroy();
    destroy(p);
    destroy(cap);
    destroy(rel);
    destroy(rel_cap);
    destroy(license);
}

#[test]
fun destruction_event_identifies_only_destroyed_record() {
    let mut s = ts::begin(@0xA);
    let (rel, rel_cap, license) = licensed(s.ctx());
    let (mut p, cap) = pressing::new_for_testing(object::id(&rel), 1, 100, s.ctx());
    p.authorize_distributor<Distributor>(&cap, &license);
    let r = new_record(&mut p);
    destroy(p);
    destroy(cap);
    destroy(rel);
    destroy(rel_cap);
    destroy(license);
    transfer::public_transfer(r, @0xB);
    s.next_tx(@0xB);
    let r = s.take_from_sender<Record>();
    let record_id = object::id(&r);
    r.destroy();
    let events = event::events_by_type<record::RecordDestroyedEvent>();
    assert_eq!(events.length(), 1);
    assert_eq!(bcs::to_bytes(&events[0]).length(), 32);
    assert_eq!(record::record_destroyed_fields_for_testing(&events[0]), record_id);
    s.end();
}

#[test, expected_failure(abort_code = pressing::EUnauthorized)]
fun foreign_cap_reauthorize_still_aborts() {
    let mut c = tx_context::dummy();
    let (rel, rel_cap, license) = licensed(&mut c);
    let (mut p, cap) = pressing::new_for_testing(object::id(&rel), 1, 100, &mut c);
    p.authorize_distributor<Distributor>(&cap, &license);
    let foreign = pressing::foreign_admin_cap_for_testing(id(@0xDEAD), &mut c);
    p.authorize_distributor<Distributor>(&foreign, &license);
    destroy(p);
    destroy(cap);
    destroy(foreign);
    destroy(rel);
    destroy(rel_cap);
    destroy(license);
}

#[test, expected_failure(abort_code = pressing::EUnauthorized)]
fun foreign_cap_missing_revoke_still_aborts() {
    let mut c = tx_context::dummy();
    let (mut p, cap) = pressing::new_for_testing(id(@0xBEEF), 1, 100, &mut c);
    let foreign = pressing::foreign_admin_cap_for_testing(id(@0xDEAD), &mut c);
    p.revoke_distributor<Distributor>(&foreign);
    destroy(p);
    destroy(cap);
    destroy(foreign);
}
