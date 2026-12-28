// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module record::record_tests;

use bps::bps;
use miso_music::{recording, release::{Self, Release, ReleaseAdminCap}};
use record::{pressing::{Self, Pressing}, record::{Self, Record}};
use release_license::release_license::{Self, ReleaseLicense};
use std::{type_name, u32, unit_test::{assert_eq, destroy}};
use sui::{derived_object, dynamic_field as df, event, test_scenario as ts};

public struct DemoIssuanceMethod() has drop;

public struct ReplacementIssuanceMethod() has drop;

public struct ImpostorIssuanceMethod() has drop;

public struct DemoKey() has copy, drop, store;

fun id(addr: address): ID {
    object::id_from_address(addr)
}

fun demo_issuance_method(): DemoIssuanceMethod {
    DemoIssuanceMethod()
}

fun replacement_issuance_method(): ReplacementIssuanceMethod {
    ReplacementIssuanceMethod()
}

fun impostor_issuance_method(): ImpostorIssuanceMethod {
    ImpostorIssuanceMethod()
}

fun new_release(ctx: &mut TxContext): (Release, ReleaseAdminCap) {
    release::new_for_testing(vector[], ctx)
}

public(package) fun licensed(ctx: &mut TxContext): (Release, ReleaseAdminCap, ReleaseLicense) {
    let (mut track, track_cap) = recording::new_for_testing(id(@0xF1), ctx);
    let (mut release, cap) = release::new(vector[release::new_release_track(&track)], ctx);
    let splits = vector[bps::new(10_000)];
    let mut license = release_license::new(&mut release, &cap, splits);
    license.authorize(&mut track, &track_cap, &release, splits);
    destroy(track);
    destroy(track_cap);
    (release, cap, license)
}

#[test]
fun authorized_issuance_method_presses_a_self_describing_extensible_record() {
    let mut ctx = tx_context::new_from_hint(@0xA, 0, 0, 0, 0);
    let (release, release_cap, license) = licensed(&mut ctx);
    let release_id = object::id(&release);
    let (mut pressing, admin_cap) = pressing::new_for_testing(release_id, 2, 100, &mut ctx);
    pressing.authorize_issuance<DemoIssuanceMethod>(&admin_cap);
    let pressing_id = object::id(&pressing);
    let mut r = record::new(&mut pressing, &license, demo_issuance_method());
    assert_eq!(r.release_id(), release_id);
    assert_eq!(r.pressing_id(), pressing_id);
    assert_eq!(r.edition(), 2);
    assert_eq!(r.number(), 1);
    assert_eq!(pressing.supply(), 1);
    assert_eq!(pressing.max_supply(), 100);
    assert!(pressing.is_issuance_authorized<DemoIssuanceMethod>());
    assert_eq!(object::id_address(&r), record::derive_address(&pressing, 1));
    let mut created_events = event::events_by_type<record::RecordCreatedEvent<DemoIssuanceMethod>>();
    assert_eq!(created_events.length(), 1);
    let (
        event_record_id,
        event_pressing_id,
        event_release_id,
        event_edition,
        number,
    ) = record::record_created_fields_for_testing(&created_events.pop_back());
    assert_eq!(event_record_id, object::id(&r));
    assert_eq!(event_pressing_id, pressing_id);
    assert_eq!(event_release_id, release_id);
    assert_eq!(event_edition, 2);
    assert_eq!(number, 1);
    df::add(r.uid_mut(), DemoKey(), b"extension");
    assert!(df::exists(r.uid(), DemoKey()));
    let _: vector<u8> = df::remove(r.uid_mut(), DemoKey());
    let record_id = object::id(&r);
    r.destroy();
    let mut destroyed_events = event::events_by_type<record::RecordDestroyedEvent>();
    assert_eq!(destroyed_events.length(), 1);
    assert_eq!(
        record::record_destroyed_fields_for_testing(&destroyed_events.pop_back()),
        record_id,
    );
    destroy(pressing);
    destroy(admin_cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test]
fun pressings_allocate_edition_local_sequences() {
    let mut ctx = tx_context::dummy();
    let (release, release_cap, license) = licensed(&mut ctx);
    let release_id = object::id(&release);
    let (mut first_pressing, first_cap) = pressing::new_for_testing(release_id, 1, 100, &mut ctx);
    let (mut second_pressing, second_cap) = pressing::new_for_testing(release_id, 2, 100, &mut ctx);
    first_pressing.authorize_issuance<DemoIssuanceMethod>(&first_cap);
    second_pressing.authorize_issuance<DemoIssuanceMethod>(&second_cap);
    let first = record::new(&mut first_pressing, &license, demo_issuance_method());
    let second = record::new(&mut second_pressing, &license, demo_issuance_method());
    let third = record::new(&mut first_pressing, &license, demo_issuance_method());
    assert_eq!(first.number(), 1);
    assert_eq!(second.number(), 1);
    assert_eq!(third.number(), 2);
    assert_eq!(first.edition(), 1);
    assert_eq!(second.edition(), 2);
    assert_eq!(first_pressing.supply(), 2);
    assert_eq!(second_pressing.supply(), 1);
    assert_eq!(object::id_address(&first), record::derive_address(&first_pressing, 1));
    assert_eq!(object::id_address(&second), record::derive_address(&second_pressing, 1));
    assert_eq!(object::id_address(&third), record::derive_address(&first_pressing, 2));
    first.destroy();
    second.destroy();
    third.destroy();
    destroy(first_pressing);
    destroy(first_cap);
    destroy(second_pressing);
    destroy(second_cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test]
fun issuance_method_replacement_continues_the_pressing_sequence() {
    let mut ctx = tx_context::dummy();
    let (release, release_cap, license) = licensed(&mut ctx);
    let (mut pressing, admin_cap) = pressing::new_for_testing(
        object::id(&release),
        1,
        100,
        &mut ctx,
    );
    pressing.authorize_issuance<DemoIssuanceMethod>(&admin_cap);
    let first = record::new(&mut pressing, &license, demo_issuance_method());
    pressing.authorize_issuance<ReplacementIssuanceMethod>(&admin_cap);
    let second = record::new(&mut pressing, &license, replacement_issuance_method());
    pressing.revoke_issuance<DemoIssuanceMethod>(&admin_cap);
    let third = record::new(&mut pressing, &license, replacement_issuance_method());
    assert_eq!(first.number(), 1);
    assert_eq!(second.number(), 2);
    assert_eq!(third.number(), 3);
    assert!(!pressing.is_issuance_authorized<DemoIssuanceMethod>());
    assert!(pressing.is_issuance_authorized<ReplacementIssuanceMethod>());
    let pressing_id = object::id(&pressing);
    let authorized = event::events_by_type<
        pressing::PressingIssuanceAuthorizedEvent<DemoIssuanceMethod>,
    >();
    assert_eq!(authorized.length(), 1);
    assert_eq!(
        pressing::pressing_issuance_authorized_fields_for_testing(&authorized[0]),
        pressing_id,
    );
    let replacement_authorized = event::events_by_type<
        pressing::PressingIssuanceAuthorizedEvent<ReplacementIssuanceMethod>,
    >();
    assert_eq!(replacement_authorized.length(), 1);
    assert_eq!(
        pressing::pressing_issuance_authorized_fields_for_testing(&replacement_authorized[0]),
        pressing_id,
    );
    let revoked = event::events_by_type<
        pressing::PressingIssuanceRevokedEvent<DemoIssuanceMethod>,
    >();
    assert_eq!(revoked.length(), 1);
    assert_eq!(pressing::pressing_issuance_revoked_fields_for_testing(&revoked[0]), pressing_id);
    first.destroy();
    second.destroy();
    third.destroy();
    destroy(pressing);
    destroy(admin_cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test, expected_failure(abort_code = pressing::EIssuanceNotAuthorized)]
fun unauthorized_issuance_method_cannot_press() {
    let mut ctx = tx_context::dummy();
    let (mut release, cap, license) = licensed(&mut ctx);
    let (mut pressing, _admin_cap) = pressing::new(&mut release, &cap, 1, 100);
    let _record = record::new(&mut pressing, &license, impostor_issuance_method());
    abort
}

#[test, expected_failure(abort_code = record::ELicenseNotAuthorized)]
fun an_authorized_issuance_method_cannot_mint_before_recording_consent() {
    let mut ctx = tx_context::dummy();
    let (mut release, cap) = release::new_for_testing(vector[id(@0xF1)], &mut ctx);
    let license = release_license::new(&mut release, &cap, vector[bps::new(10_000)]);
    let (mut pressing, admin_cap) = pressing::new(&mut release, &cap, 1, 100);
    pressing.authorize_issuance<DemoIssuanceMethod>(&admin_cap);
    let _record = record::new(&mut pressing, &license, demo_issuance_method());
    abort
}

#[test, expected_failure(abort_code = record::EWrongReleaseLicense)]
fun wrong_release_license_cannot_mint() {
    let mut ctx = tx_context::dummy();
    let (release, _release_cap, _license) = licensed(&mut ctx);
    let (_other, _other_cap, other_license) = licensed(&mut ctx);
    let (mut pressing, admin_cap) = pressing::new_for_testing(
        object::id(&release),
        1,
        100,
        &mut ctx,
    );
    pressing.authorize_issuance<DemoIssuanceMethod>(&admin_cap);
    let _record = record::new(&mut pressing, &other_license, demo_issuance_method());
    abort
}

#[test, expected_failure(abort_code = pressing::EIssuanceNotAuthorized)]
fun revoked_issuance_method_cannot_press() {
    let mut ctx = tx_context::dummy();
    let (release, release_cap, license) = licensed(&mut ctx);
    let (mut pressing, admin_cap) = pressing::new_for_testing(
        object::id(&release),
        1,
        100,
        &mut ctx,
    );
    pressing.authorize_issuance<DemoIssuanceMethod>(&admin_cap);
    pressing.revoke_issuance<DemoIssuanceMethod>(&admin_cap);
    let record = record::new(&mut pressing, &license, demo_issuance_method());
    record.destroy();
    destroy(pressing);
    destroy(admin_cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test, expected_failure(abort_code = pressing::EMaxSupplyReached)]
fun capped_pressing_rejects_the_next_record_after_its_maximum() {
    let mut ctx = tx_context::dummy();
    let (release, release_cap, license) = licensed(&mut ctx);
    let (mut pressing, admin_cap) = pressing::new_for_testing(
        object::id(&release),
        1,
        2,
        &mut ctx,
    );
    pressing.authorize_issuance<DemoIssuanceMethod>(&admin_cap);
    let first = record::new(&mut pressing, &license, demo_issuance_method());
    let second = record::new(&mut pressing, &license, demo_issuance_method());
    first.destroy();
    second.destroy();
    let record = record::new(&mut pressing, &license, demo_issuance_method());
    record.destroy();
    destroy(pressing);
    destroy(admin_cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test]
fun release_derives_one_pressing_per_edition() {
    let mut ctx = tx_context::new_from_hint(@0xA, 0, 0, 0, 0);
    let (mut release, release_cap) = new_release(&mut ctx);
    let release_id = object::id(&release);
    let (first, first_cap) = pressing::new(
        &mut release,
        &release_cap,
        1,
        100,
    );
    let (second, second_cap) = pressing::new(
        &mut release,
        &release_cap,
        2,
        500,
    );
    assert_eq!(object::id_address(&first), pressing::derive_address(&release, 1));
    assert_eq!(object::id_address(&second), pressing::derive_address(&release, 2));
    assert_eq!(object::id_address(&first_cap), pressing::derive_admin_cap_address(&first));
    assert_eq!(first_cap.pressing_id(), object::id(&first));
    assert_eq!(first.release_id(), release_id);
    assert_eq!(first.edition(), 1);
    assert_eq!(first.max_supply(), 100);
    assert_eq!(second.edition(), 2);
    assert_eq!(second.max_supply(), 500);
    let created = event::events_by_type<pressing::PressingCreatedEvent>();
    assert_eq!(created.length(), 2);
    let (
        pressing_id,
        pressing_admin_cap_id,
        event_release_id,
        edition,
        max_supply,
    ) = pressing::pressing_created_fields_for_testing(&created[1]);
    assert_eq!(pressing_id, object::id(&second));
    assert_eq!(pressing_admin_cap_id, object::id(&second_cap));
    assert_eq!(event_release_id, release_id);
    assert_eq!(edition, 2);
    assert_eq!(max_supply, 500);
    destroy(first);
    destroy(first_cap);
    destroy(second);
    destroy(second_cap);
    destroy(release);
    destroy(release_cap);
}

#[test, expected_failure(abort_code = derived_object::EObjectAlreadyExists)]
fun release_cannot_create_the_same_edition_twice() {
    let mut ctx = tx_context::dummy();
    let (mut release, release_cap) = new_release(&mut ctx);
    let (first, first_cap) = pressing::new(
        &mut release,
        &release_cap,
        1,
        100,
    );
    let (second, second_cap) = pressing::new(
        &mut release,
        &release_cap,
        1,
        100,
    );
    destroy(first);
    destroy(first_cap);
    destroy(second);
    destroy(second_cap);
    destroy(release);
    destroy(release_cap);
}

#[test, expected_failure(abort_code = pressing::EUnauthorized)]
fun issuance_method_authorization_requires_the_matching_pressing_cap() {
    let mut ctx = tx_context::dummy();
    let (release, release_cap, license) = licensed(&mut ctx);
    let (mut pressing, admin_cap) = pressing::new_for_testing(
        object::id(&release),
        1,
        100,
        &mut ctx,
    );
    let foreign_cap = pressing::foreign_admin_cap_for_testing(id(@0xDEAD), &mut ctx);
    pressing.authorize_issuance<DemoIssuanceMethod>(&foreign_cap);
    destroy(pressing);
    destroy(admin_cap);
    destroy(foreign_cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test, expected_failure(abort_code = release::EUnauthorized)]
fun foreign_release_cap_with_invalid_bounds_aborts_unauthorized() {
    let mut ctx = tx_context::dummy();
    let (mut release, release_cap) = new_release(&mut ctx);
    let (other_release, other_release_cap) = new_release(&mut ctx);
    let (pressing, pressing_cap) = pressing::new(&mut release, &other_release_cap, 0, 0);
    destroy(pressing);
    destroy(pressing_cap);
    destroy(release);
    destroy(release_cap);
    destroy(other_release);
    destroy(other_release_cap);
}

#[test, expected_failure(abort_code = pressing::EZeroEdition)]
fun edition_zero_is_rejected() {
    let mut ctx = tx_context::dummy();
    let (mut release, release_cap) = new_release(&mut ctx);
    let (pressing, pressing_cap) = pressing::new(&mut release, &release_cap, 0, 100);
    destroy(pressing);
    destroy(pressing_cap);
    destroy(release);
    destroy(release_cap);
}

#[test, expected_failure(abort_code = pressing::EZeroMaxSupply)]
fun capped_pressing_rejects_zero_maximum() {
    let mut ctx = tx_context::dummy();
    let (mut release, release_cap) = new_release(&mut ctx);
    let (pressing, pressing_cap) = pressing::new(&mut release, &release_cap, 1, 0);
    destroy(pressing);
    destroy(pressing_cap);
    destroy(release);
    destroy(release_cap);
}

#[test]
fun record_supports_framework_public_transfer() {
    let mut scenario = ts::begin(@0xA);
    let (release, release_cap, license) = licensed(scenario.ctx());
    let (mut pressing, admin_cap) = pressing::new_for_testing(
        object::id(&release),
        1,
        100,
        scenario.ctx(),
    );
    pressing.authorize_issuance<DemoIssuanceMethod>(&admin_cap);
    let record = record::new(&mut pressing, &license, demo_issuance_method());
    let record_id = object::id(&record);
    destroy(pressing);
    destroy(admin_cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
    transfer::public_transfer(record, @0xB);
    scenario.next_tx(@0xB);
    let received = scenario.take_from_sender<Record>();
    assert_eq!(object::id(&received), record_id);
    received.destroy();
    scenario.end();
}

#[test]
fun pressing_supports_extensions_before_becoming_shared() {
    let mut scenario = ts::begin(@0xA);
    let (mut pressing, admin_cap) = pressing::new_for_testing(
        id(@0xBEEF),
        1,
        100,
        scenario.ctx(),
    );
    df::add(pressing.uid_mut(&admin_cap), DemoKey(), b"extension");
    assert!(df::exists(pressing.uid(), DemoKey()));
    let _: vector<u8> = df::remove(pressing.uid_mut(&admin_cap), DemoKey());
    destroy(admin_cap);
    let event_count = event::num_events();
    pressing.share();
    assert_eq!(event::num_events(), event_count);
    scenario.next_tx(@0xB);
    let pressing = scenario.take_shared<Pressing>();
    assert_eq!(pressing.edition(), 1);
    ts::return_shared(pressing);
    scenario.end();
}

#[test, expected_failure(abort_code = pressing::EPreviousEditionNotFound)]
fun first_edition_cannot_be_skipped() {
    let mut ctx = tx_context::dummy();
    let (mut release, release_cap) = new_release(&mut ctx);
    let (p, cap) = pressing::new(&mut release, &release_cap, 2, 10);
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(release_cap);
}

#[test, expected_failure(abort_code = pressing::EPreviousEditionNotFound)]
fun intermediate_edition_cannot_be_skipped() {
    let mut ctx = tx_context::dummy();
    let (mut release, release_cap) = new_release(&mut ctx);
    let (first, cap) = pressing::new(&mut release, &release_cap, 1, 10);
    destroy(first);
    destroy(cap);
    let (p, cap) = pressing::new(&mut release, &release_cap, 3, 10);
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(release_cap);
}

#[test, expected_failure(abort_code = pressing::EPreviousEditionNotFound)]
fun predecessor_must_belong_to_the_same_release() {
    let mut ctx = tx_context::dummy();
    let (mut first_release, first_release_cap) = new_release(&mut ctx);
    let (p, cap) = pressing::new(&mut first_release, &first_release_cap, 1, 10);
    destroy(p);
    destroy(cap);
    let (mut other_release, other_release_cap) = new_release(&mut ctx);
    let (p, cap) = pressing::new(&mut other_release, &other_release_cap, 2, 10);
    destroy(p);
    destroy(cap);
    destroy(first_release);
    destroy(first_release_cap);
    destroy(other_release);
    destroy(other_release_cap);
}

#[test, expected_failure(abort_code = pressing::EMaxSupplyReached)]
fun issuance_method_rotation_cannot_reset_the_supply_cap() {
    let mut ctx = tx_context::dummy();
    let (release, release_cap, license) = licensed(&mut ctx);
    let (mut p, cap) = pressing::new_for_testing(object::id(&release), 1, 1, &mut ctx);
    p.authorize_issuance<DemoIssuanceMethod>(&cap);
    record::new(&mut p, &license, demo_issuance_method()).destroy();
    p.revoke_issuance<DemoIssuanceMethod>(&cap);
    p.authorize_issuance<ReplacementIssuanceMethod>(&cap);
    record::new(&mut p, &license, replacement_issuance_method()).destroy();
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test]
fun boundary_editions_preserve_record_and_event_provenance() {
    let mut ctx = tx_context::dummy();
    let (release, release_cap, license) = licensed(&mut ctx);
    let release_id = object::id(&release);
    vector[1u16, 65_535u16].do!(|edition| {
        let (mut p, cap) = pressing::new_for_testing(release_id, edition, 1, &mut ctx);
        p.authorize_issuance<DemoIssuanceMethod>(&cap);
        let r = record::new(&mut p, &license, demo_issuance_method());
        assert_eq!(p.edition(), edition);
        assert_eq!(r.edition(), edition);
        let mut events = event::events_by_type<record::RecordCreatedEvent<DemoIssuanceMethod>>();
        let (_, event_pressing_id, _, _, _) = record::record_created_fields_for_testing(
            &events.pop_back(),
        );
        assert_eq!(event_pressing_id, object::id(&p));
        r.destroy();
        destroy(p);
        destroy(cap);
    });
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test, expected_failure(abort_code = pressing::EPreviousEditionNotFound)]
fun maximum_edition_still_requires_its_predecessor() {
    let mut ctx = tx_context::dummy();
    let (mut release, release_cap) = new_release(&mut ctx);
    let (p, cap) = pressing::new(&mut release, &release_cap, 65_535, 1);
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(release_cap);
}

#[test, expected_failure(abort_code = pressing::EUnauthorized)]
fun uid_mut_requires_the_matching_pressing_cap() {
    let mut ctx = tx_context::dummy();
    let (mut pressing, admin_cap) = pressing::new_for_testing(id(@0xBEEF), 1, 100, &mut ctx);
    let foreign_cap = pressing::foreign_admin_cap_for_testing(id(@0xDEAD), &mut ctx);
    let _ = pressing.uid_mut(&foreign_cap);
    destroy(pressing);
    destroy(admin_cap);
    destroy(foreign_cap);
}

#[test, expected_failure(abort_code = release::EUnauthorized)]
fun pressing_requires_the_matching_release_cap() {
    let mut ctx = tx_context::dummy();
    let (mut release, release_cap) = new_release(&mut ctx);
    let (other_release, other_cap) = new_release(&mut ctx);
    let (p, cap) = pressing::new(&mut release, &other_cap, 1, 10);
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(release_cap);
    destroy(other_release);
    destroy(other_cap);
}

#[test]
fun published_release_derives_a_pressing() {
    let mut scenario = ts::begin(@0xA);
    let (release, release_cap) = new_release(scenario.ctx());
    let release_id = object::id(&release);
    release.share();
    scenario.next_tx(@0xA);
    let mut release = scenario.take_shared<Release>();
    let (p, cap) = pressing::new(&mut release, &release_cap, 1, 10);
    assert_eq!(object::id_address(&p), pressing::derive_address(&release, 1));
    assert_eq!(p.release_id(), release_id);
    ts::return_shared(release);
    destroy(p);
    destroy(cap);
    destroy(release_cap);
    scenario.end();
}

#[test]
fun maximum_supply_is_accepted_and_pressable() {
    let mut ctx = tx_context::dummy();
    let (mut release, release_cap) = new_release(&mut ctx);
    let (p, cap) = pressing::new(&mut release, &release_cap, 1, u32::max_value!());
    assert_eq!(p.max_supply(), u32::max_value!());
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(release_cap);
}

#[test]
fun record_presses_up_to_the_maximum_supply() {
    let mut ctx = tx_context::dummy();
    let max = u32::max_value!();
    let (release, release_cap, license) = licensed(&mut ctx);
    let (mut p, cap) = pressing::new_for_testing(object::id(&release), 1, max, &mut ctx);
    p.authorize_issuance<DemoIssuanceMethod>(&cap);
    p.set_supply_for_testing(max - 1);
    let r = record::new(&mut p, &license, demo_issuance_method());
    assert_eq!(r.number(), max);
    assert_eq!(p.supply(), max);
    r.destroy();
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test, expected_failure(abort_code = pressing::EMaxSupplyReached)]
fun maximum_supply_rejects_the_next_record() {
    let mut ctx = tx_context::dummy();
    let max = u32::max_value!();
    let (release, release_cap, license) = licensed(&mut ctx);
    let (mut p, cap) = pressing::new_for_testing(object::id(&release), 1, max, &mut ctx);
    p.authorize_issuance<DemoIssuanceMethod>(&cap);
    p.set_supply_for_testing(max);
    record::new(&mut p, &license, demo_issuance_method()).destroy();
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test]
fun shared_pressing_presses_the_next_record() {
    let mut scenario = ts::begin(@0xA);
    let (release, release_cap, license) = licensed(scenario.ctx());
    let (mut p, cap) = pressing::new_for_testing(object::id(&release), 1, 10, scenario.ctx());
    p.authorize_issuance<DemoIssuanceMethod>(&cap);
    p.share();
    scenario.next_tx(@0xB);
    let mut p = scenario.take_shared<Pressing>();
    let r = record::new(&mut p, &license, demo_issuance_method());
    assert_eq!(r.number(), 1);
    assert_eq!(object::id_address(&r), record::derive_address(&p, 1));
    assert_eq!(p.supply(), 1);
    ts::return_shared(p);
    r.destroy();
    destroy(cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
    scenario.end();
}

#[test]
fun release_to_record_derivation_chain() {
    let mut ctx = tx_context::dummy();
    let (mut release, release_cap, license) = licensed(&mut ctx);
    let release_id = object::id(&release);
    let (mut p, cap) = pressing::new(&mut release, &release_cap, 1, 10);
    p.authorize_issuance<DemoIssuanceMethod>(&cap);
    let pressing_id = object::id(&p);
    assert_eq!(pressing_id.to_address(), pressing::derive_address(&release, 1));
    let first = record::new(&mut p, &license, demo_issuance_method());
    let second = record::new(&mut p, &license, demo_issuance_method());
    assert_eq!(object::id_address(&first), record::derive_address(&p, 1));
    assert_eq!(object::id_address(&second), record::derive_address(&p, 2));
    assert_eq!(first.release_id(), release_id);
    assert_eq!(first.pressing_id(), pressing_id);
    first.destroy();
    second.destroy();
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test]
fun revoking_one_of_two_issuance_methods_keeps_the_other() {
    let mut ctx = tx_context::dummy();
    let (release, release_cap, license) = licensed(&mut ctx);
    let (mut p, cap) = pressing::new_for_testing(object::id(&release), 1, 10, &mut ctx);
    p.authorize_issuance<DemoIssuanceMethod>(&cap);
    p.authorize_issuance<ReplacementIssuanceMethod>(&cap);
    p.revoke_issuance<DemoIssuanceMethod>(&cap);
    assert!(!p.is_issuance_authorized<DemoIssuanceMethod>());
    assert!(p.is_issuance_authorized<ReplacementIssuanceMethod>());
    assert!(!p.is_issuance_authorized<ImpostorIssuanceMethod>());
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}

#[test]
fun issuance_methods_view_lists_authorized_types() {
    let mut ctx = tx_context::dummy();
    let (release, release_cap, license) = licensed(&mut ctx);
    let (mut p, cap) = pressing::new_for_testing(object::id(&release), 1, 10, &mut ctx);
    assert!(p.issuance_methods().is_empty());
    p.authorize_issuance<DemoIssuanceMethod>(&cap);
    p.authorize_issuance<ReplacementIssuanceMethod>(&cap);
    assert_eq!(
        *p.issuance_methods().keys(),
        vector[
            type_name::with_defining_ids<DemoIssuanceMethod>(),
            type_name::with_defining_ids<ReplacementIssuanceMethod>(),
        ],
    );
    p.revoke_issuance<DemoIssuanceMethod>(&cap);
    assert_eq!(
        *p.issuance_methods().keys(),
        vector[type_name::with_defining_ids<ReplacementIssuanceMethod>()],
    );
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(release_cap);
    destroy(license);
}
