// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module release_license::release_license_tests;

use bps::bps::{Self, BPS};
use miso_music::{
    recording::{Self, Recording, RecordingAdminCap},
    release::{Self, Release, ReleaseAdminCap}
};
use release_license::release_license::{
    Self,
    ReleaseLicense,
    ReleaseLicenseCreatedEvent,
    ReleaseLicenseAuthorizedEvent,
    ReleaseLicenseDistributorApprovedEvent,
    ReleaseLicenseDistributorRemovedEvent,
    ReleaseLicenseSplitsSetEvent,
    ReleaseAuthorizationGrantedEvent,
    ReleaseAuthorizationRevokedEvent,
    ReleaseRevenueForwardedEvent,
};
use std::{type_name, u64, u8, unit_test::{assert_eq, destroy}};
use sui::{
    accumulator::{Self, AccumulatorRoot},
    balance,
    coin::{Self, Coin},
    derived_object,
    event::{Self, events_by_type},
    test_scenario::{Self, Scenario}
};

const ARTIST: address = @0xA1;

public struct USD() has drop;

public struct EUR() has drop;

public struct DistributorA() has drop;

public struct DistributorB() has drop;

// === Helpers ===

fun id_of(addr: address): ID { object::id_from_address(addr) }

fun next_tx_at(ts: &mut Scenario, sender: address, timestamp_ms: u64) {
    ts.next_tx(sender);
    let builder = ts.ctx_builder().set_clock_timestamp(timestamp_ms);
    ts.next_with_context(builder);
}

fun begin(): Scenario {
    let mut ts = test_scenario::begin(@0x0);
    accumulator::create_for_testing(ts.ctx());
    ts
}

fun recordings(ts: &mut Scenario, n: u64): vector<ID> {
    vector::tabulate!(n, |_| id_of(ts.ctx().fresh_object_address()))
}

fun new_recording(ts: &mut Scenario): (Recording, RecordingAdminCap) {
    let composition_id = id_of(ts.ctx().fresh_object_address());
    recording::new_for_testing(composition_id, ts.ctx())
}

fun new_recordings(ts: &mut Scenario, n: u64): (vector<Recording>, vector<RecordingAdminCap>) {
    let mut recordings = vector[];
    let mut caps = vector[];
    n.do!(|_| {
        let (recording, cap) = new_recording(ts);
        recordings.push_back(recording);
        caps.push_back(cap);
    });
    (recordings, caps)
}

fun new_release(ts: &mut Scenario, recording_ids: vector<ID>): (Release, ReleaseAdminCap) {
    release::new_for_testing(recording_ids, ts.ctx())
}

fun splits(values: vector<u16>): vector<BPS> {
    values.map!(|value| bps::new(value))
}

fun full_split(n: u64): vector<u16> {
    vector::tabulate!(n, |i| if (i == 0) 10_000 - 39 * ((n - 1) as u16) else 39)
}

fun licensed(ts: &mut Scenario, values: vector<u16>): (Release, ReleaseAdminCap, ReleaseLicense) {
    let recording_ids = recordings(ts, values.length());
    let (mut release, cap) = new_release(ts, recording_ids);
    let license = release_license::new(&mut release, &cap, splits(values));
    (release, cap, license)
}

fun licensed_recordings(
    ts: &mut Scenario,
    values: vector<u16>,
): (vector<Recording>, vector<RecordingAdminCap>, Release, ReleaseAdminCap, ReleaseLicense) {
    let (recordings, caps) = new_recordings(ts, values.length());
    let recording_ids = recordings.map_ref!(|recording| object::id(recording));
    let (mut release, cap) = new_release(ts, recording_ids);
    let license = release_license::new(&mut release, &cap, splits(values));
    (recordings, caps, release, cap, license)
}

fun authorize_track(
    license: &mut ReleaseLicense,
    release: &Release,
    recordings: &mut vector<Recording>,
    caps: &vector<RecordingAdminCap>,
    i: u64,
) {
    let splits = *license.splits();
    release_license::authorize(license, &mut recordings[i], &caps[i], release, splits);
}

fun revoke_track(
    license: &mut ReleaseLicense,
    recordings: &mut vector<Recording>,
    caps: &vector<RecordingAdminCap>,
    i: u64,
) {
    release_license::revoke(license, &mut recordings[i], &caps[i]);
}

fun forwarded(): vector<vector<u64>> {
    events_by_type<ReleaseRevenueForwardedEvent<USD>>().map!(|event| {
        let (_, _, values, _) = release_license::release_revenue_forwarded_fields_for_testing(
            &event,
        );
        values
    })
}

fun forward(values: vector<u16>, value: u64): (vector<vector<u64>>, vector<u64>) {
    let mut ts = begin();
    let (release, cap, license) = licensed(&mut ts, values);
    release_license::forward(&license, &release, balance::create_for_testing<USD>(value));
    let remainders = events_by_type<ReleaseRevenueForwardedEvent<USD>>().map!(|event| {
        let (_, _, _, remainder) = release_license::release_revenue_forwarded_fields_for_testing(
            &event,
        );
        remainder
    });
    let values = forwarded();
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
    (values, remainders)
}

// === Licensing ===

#[test]
fun new_creates_an_authorizing_license_at_the_derived_address() {
    let mut ts = begin();
    let recording_ids = recordings(&mut ts, 2);
    let (mut release, cap) = new_release(&mut ts, recording_ids);
    assert!(!release_license::has_license(&release));
    let license = release_license::new(&mut release, &cap, splits(vector[3_000, 7_000]));
    assert!(release_license::has_license(&release));
    assert_eq!(license.release_id(), object::id(&release));
    assert_eq!(*license.splits(), splits(vector[3_000, 7_000]));
    assert!(!license.is_authorized());
    assert_eq!(license.authorized_recording_count(), 0);
    assert_eq!(object::id_address(&license), release_license::derive_address(&release));
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun new_emits_its_payload() {
    let mut ts = begin();
    let (release, cap, license) = licensed(&mut ts, vector[8_000, 2_000]);
    let events = events_by_type<ReleaseLicenseCreatedEvent>();
    assert_eq!(events.length(), 1);
    let (
        release_id,
        license_id,
        event_splits,
    ) = release_license::release_license_created_fields_for_testing(
        &events[0],
    );
    assert_eq!(release_id, object::id(&release));
    assert_eq!(license_id, object::id(&license));
    assert_eq!(event_splits, vector[8_000, 2_000]);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun share_shares_the_license() {
    let mut ts = begin();
    let (release, cap, license) = licensed(&mut ts, vector[10_000]);
    let license_id = object::id(&license);
    license.share();
    ts.next_tx(ARTIST);
    let license = ts.take_shared_by_id<ReleaseLicense>(license_id);
    assert_eq!(license.release_id(), object::id(&release));
    test_scenario::return_shared(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test, expected_failure(abort_code = derived_object::EObjectAlreadyExists)]
fun licensing_a_release_twice_aborts() {
    let mut ts = begin();
    let (mut release, cap, _license) = licensed(&mut ts, vector[5_000, 5_000]);
    let _again = release_license::new(&mut release, &cap, splits(vector[2_000, 8_000]));
    abort
}

#[test, expected_failure(abort_code = release_license::EWrongSplitCount)]
fun too_few_splits_are_rejected() {
    let mut ts = begin();
    let recording_ids = recordings(&mut ts, 3);
    let (mut release, cap) = new_release(&mut ts, recording_ids);
    let _license = release_license::new(&mut release, &cap, splits(vector[5_000, 5_000]));
    abort
}

#[test, expected_failure(abort_code = release_license::EWrongSplitCount)]
fun too_many_splits_are_rejected() {
    let mut ts = begin();
    let recording_ids = recordings(&mut ts, 1);
    let (mut release, cap) = new_release(&mut ts, recording_ids);
    let _license = release_license::new(&mut release, &cap, splits(vector[5_000, 5_000]));
    abort
}

#[test, expected_failure(abort_code = release_license::ESplitNotFull)]
fun splits_totalling_9_999_are_rejected() {
    let mut ts = begin();
    let recording_ids = recordings(&mut ts, 2);
    let (mut release, cap) = new_release(&mut ts, recording_ids);
    let _license = release_license::new(&mut release, &cap, splits(vector[5_000, 4_999]));
    abort
}

#[test, expected_failure(abort_code = release_license::ESplitNotFull)]
fun splits_totalling_10_001_are_rejected() {
    let mut ts = begin();
    let recording_ids = recordings(&mut ts, 2);
    let (mut release, cap) = new_release(&mut ts, recording_ids);
    let _license = release_license::new(&mut release, &cap, splits(vector[5_000, 5_001]));
    abort
}

#[test, expected_failure(abort_code = release::EUnauthorized)]
fun a_foreign_cap_cannot_license_a_release() {
    let mut ts = begin();
    let recording_ids = recordings(&mut ts, 1);
    let (mut release, _cap) = new_release(&mut ts, recording_ids);
    let (_other, other_cap) = new_release(&mut ts, recording_ids);
    let _license = release_license::new(&mut release, &other_cap, splits(vector[10_000]));
    abort
}

#[test, expected_failure(abort_code = release::EUnauthorized)]
fun a_foreign_cap_with_invalid_splits_aborts_unauthorized() {
    let mut ts = begin();
    let recording_ids = recordings(&mut ts, 1);
    let (mut release, _cap) = new_release(&mut ts, recording_ids);
    let (_other, other_cap) = new_release(&mut ts, recording_ids);
    let _license = release_license::new(&mut release, &other_cap, vector[]);
    abort
}

#[test]
fun a_zero_split_track_is_accepted_and_receives_nothing() {
    let mut ts = begin();
    let (release, cap, license) = licensed(&mut ts, vector[0, 10_000, 0]);
    release_license::forward(&license, &release, balance::create_for_testing<USD>(100));
    assert_eq!(forwarded(), vector[vector[0, 100, 0]]);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

// === Splits ===

#[test]
fun set_splits_replaces_the_splits_before_any_authorization() {
    let mut ts = begin();
    let (release, cap, mut license) = licensed(&mut ts, vector[5_000, 5_000]);
    release_license::set_splits(&mut license, &cap, splits(vector[7_000, 3_000]));
    assert_eq!(*license.splits(), splits(vector[7_000, 3_000]));
    let events = events_by_type<ReleaseLicenseSplitsSetEvent>();
    assert_eq!(events.length(), 1);
    let (
        release_id,
        license_id,
        event_splits,
    ) = release_license::release_license_splits_set_fields_for_testing(
        &events[0],
    );
    assert_eq!(release_id, object::id(&release));
    assert_eq!(license_id, object::id(&license));
    assert_eq!(event_splits, vector[7_000, 3_000]);
    release_license::forward(&license, &release, balance::create_for_testing<USD>(100));
    assert_eq!(forwarded(), vector[vector[70, 30]]);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun setting_the_same_splits_is_a_silent_no_op() {
    let mut ts = begin();
    let (release, cap, mut license) = licensed(&mut ts, vector[5_000, 5_000]);
    let events_before = event::num_events();
    release_license::set_splits(&mut license, &cap, splits(vector[5_000, 5_000]));
    assert_eq!(event::num_events(), events_before);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun splits_unlock_again_when_every_authorization_is_revoked() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    revoke_track(&mut license, &mut recordings, &caps, 0);
    release_license::set_splits(&mut license, &cap, splits(vector[6_000, 4_000]));
    assert_eq!(*license.splits(), splits(vector[6_000, 4_000]));
    destroy(recordings);
    destroy(caps);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test, expected_failure(abort_code = release_license::ESplitsLocked)]
fun splits_lock_at_the_first_authorization() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    release_license::set_splits(&mut license, &cap, splits(vector[6_000, 4_000]));
    abort
}

#[test, expected_failure(abort_code = release_license::ESplitsLocked)]
fun splits_stay_locked_once_authorized() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    authorize_track(&mut license, &release, &mut recordings, &caps, 1);
    release_license::set_splits(&mut license, &cap, splits(vector[6_000, 4_000]));
    abort
}

#[test, expected_failure(abort_code = release_license::EUnauthorized)]
fun another_releases_cap_cannot_set_splits() {
    let mut ts = begin();
    let (_release, _cap, mut license) = licensed(&mut ts, vector[10_000]);
    let (_other, other_cap, _other_license) = licensed(&mut ts, vector[10_000]);
    release_license::set_splits(&mut license, &other_cap, splits(vector[10_000]));
    abort
}

#[test, expected_failure(abort_code = release_license::EUnauthorized)]
fun another_releases_cap_cannot_set_splits_when_locked() {
    let mut ts = begin();
    let (mut recordings, caps, release, _cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    let (_other, other_cap, _other_license) = licensed(&mut ts, vector[10_000]);
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    release_license::set_splits(&mut license, &other_cap, splits(vector[6_000, 4_000]));
    abort
}

#[test, expected_failure(abort_code = release_license::EWrongSplitCount)]
fun set_splits_checks_the_split_count() {
    let mut ts = begin();
    let (_release, cap, mut license) = licensed(&mut ts, vector[5_000, 5_000]);
    release_license::set_splits(&mut license, &cap, splits(vector[10_000]));
    abort
}

#[test, expected_failure(abort_code = release_license::ESplitNotFull)]
fun set_splits_checks_the_total() {
    let mut ts = begin();
    let (_release, cap, mut license) = licensed(&mut ts, vector[5_000, 5_000]);
    release_license::set_splits(&mut license, &cap, splits(vector[5_000, 4_000]));
    abort
}

// === Authorization ===

#[test]
fun authorize_records_the_grant_and_emits_it() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[2_500, 2_500, 5_000],
    );
    let release_id = object::id(&release);
    assert!(!release_license::has_release_authorization(&recordings[2], release_id));
    authorize_track(&mut license, &release, &mut recordings, &caps, 2);
    assert!(release_license::has_release_authorization(&recordings[2], release_id));
    assert!(!release_license::has_release_authorization(&recordings[0], release_id));
    assert_eq!(license.authorized_recording_count(), 1);
    assert!(!license.is_authorized());
    let events = events_by_type<ReleaseAuthorizationGrantedEvent>();
    assert_eq!(events.length(), 1);
    let (
        recording_id,
        event_release_id,
        license_id,
        splits_bps,
        authorized_recording_count,
    ) = release_license::release_authorization_granted_fields_for_testing(
        &events[0],
    );
    assert_eq!(recording_id, object::id(&recordings[2]));
    assert_eq!(event_release_id, release_id);
    assert_eq!(license_id, object::id(&license));
    assert_eq!(splits_bps, vector[2_500, 2_500, 5_000]);
    assert_eq!(authorized_recording_count, 1);
    assert_eq!(events_by_type<ReleaseLicenseAuthorizedEvent>().length(), 0);
    destroy(recordings);
    destroy(caps);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun the_last_authorization_authorizes_the_license() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[2_500, 2_500, 5_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 1);
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    assert!(!license.is_authorized());
    authorize_track(&mut license, &release, &mut recordings, &caps, 2);
    assert!(license.is_authorized());
    assert_eq!(license.authorized_recording_count(), 3);
    let events = events_by_type<ReleaseLicenseAuthorizedEvent>();
    assert_eq!(events.length(), 1);
    let (release_id, license_id) = release_license::release_license_authorized_fields_for_testing(
        &events[0],
    );
    assert_eq!(release_id, object::id(&release));
    assert_eq!(license_id, object::id(&license));
    destroy(recordings);
    destroy(caps);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun a_single_track_release_is_authorized_by_its_one_recording() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[10_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    assert!(license.is_authorized());
    destroy(recordings);
    destroy(caps);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test, expected_failure(abort_code = release_license::ERecordingAlreadyAuthorized)]
fun authorizing_twice_aborts() {
    let mut ts = begin();
    let (mut recordings, caps, release, _cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    abort
}

#[test, expected_failure(abort_code = release_license::ERecordingAlreadyAuthorized)]
fun authorizing_an_authorized_license_aborts() {
    let mut ts = begin();
    let (mut recordings, caps, release, _cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    authorize_track(&mut license, &release, &mut recordings, &caps, 1);
    authorize_track(&mut license, &release, &mut recordings, &caps, 1);
    abort
}

#[test, expected_failure(abort_code = release_license::ELicenseAlreadyAuthorized)]
fun an_authorized_license_cannot_be_revoked() {
    let mut ts = begin();
    let (mut recordings, caps, release, _cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    authorize_track(&mut license, &release, &mut recordings, &caps, 1);
    revoke_track(&mut license, &mut recordings, &caps, 1);
    abort
}

#[test]
fun revoking_while_authorizing_lowers_the_count_and_emits_it() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[2_500, 2_500, 5_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    authorize_track(&mut license, &release, &mut recordings, &caps, 2);
    revoke_track(&mut license, &mut recordings, &caps, 0);
    assert_eq!(license.authorized_recording_count(), 1);
    assert!(!release_license::has_release_authorization(&recordings[0], object::id(&release)));
    let revoked = events_by_type<ReleaseAuthorizationRevokedEvent>();
    assert_eq!(revoked.length(), 1);
    let (
        recording_id,
        release_id,
        license_id,
        authorized_recording_count,
    ) = release_license::release_authorization_revoked_fields_for_testing(
        &revoked[0],
    );
    assert_eq!(recording_id, object::id(&recordings[0]));
    assert_eq!(release_id, object::id(&release));
    assert_eq!(license_id, object::id(&license));
    assert_eq!(authorized_recording_count, 1);
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    authorize_track(&mut license, &release, &mut recordings, &caps, 1);
    assert!(license.is_authorized());
    destroy(recordings);
    destroy(caps);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun a_recording_authorizes_each_release_separately() {
    let mut ts = begin();
    let (mut recording, recording_cap) = new_recording(&mut ts);
    let other_id = id_of(ts.ctx().fresh_object_address());
    let (mut release_a, cap_a) = new_release(&mut ts, vector[object::id(&recording)]);
    let (mut release_b, cap_b) = new_release(&mut ts, vector[object::id(&recording), other_id]);
    let mut license_a = release_license::new(&mut release_a, &cap_a, splits(vector[10_000]));
    let mut license_b = release_license::new(
        &mut release_b,
        &cap_b,
        splits(vector[5_000, 5_000]),
    );
    release_license::authorize(
        &mut license_a,
        &mut recording,
        &recording_cap,
        &release_a,
        splits(vector[10_000]),
    );
    release_license::authorize(
        &mut license_b,
        &mut recording,
        &recording_cap,
        &release_b,
        splits(vector[5_000, 5_000]),
    );
    release_license::revoke(&mut license_b, &mut recording, &recording_cap);
    assert!(release_license::has_release_authorization(&recording, object::id(&release_a)));
    assert!(!release_license::has_release_authorization(&recording, object::id(&release_b)));
    assert!(license_a.is_authorized());
    assert_eq!(license_b.authorized_recording_count(), 0);
    destroy(recording);
    destroy(recording_cap);
    destroy(license_a);
    destroy(license_b);
    destroy(release_a);
    destroy(cap_a);
    destroy(release_b);
    destroy(cap_b);
    ts.end();
}

#[test]
fun max_tracks_are_authorized_by_every_recording() {
    let mut ts = begin();
    let n = u8::max_value!() as u64;
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        full_split(n),
    );
    n.do!(|i| authorize_track(&mut license, &release, &mut recordings, &caps, i));
    assert!(license.is_authorized());
    assert_eq!(license.authorized_recording_count(), u8::max_value!());
    destroy(recordings);
    destroy(caps);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test, expected_failure(abort_code = release_license::ERecordingNotFound)]
fun a_recording_off_the_tracklist_cannot_authorize() {
    let mut ts = begin();
    let (mut recording, recording_cap) = new_recording(&mut ts);
    let (release, _cap, mut license) = licensed(&mut ts, vector[5_000, 5_000]);
    release_license::authorize(
        &mut license,
        &mut recording,
        &recording_cap,
        &release,
        splits(vector[5_000, 5_000]),
    );
    abort
}

#[test, expected_failure(abort_code = release_license::ESplitsChanged)]
fun authorize_rejects_splits_changed_after_they_were_read() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    let seen = *license.splits();
    release_license::set_splits(&mut license, &cap, splits(vector[1, 9_999]));
    release_license::authorize(&mut license, &mut recordings[0], &caps[0], &release, seen);
    abort
}

#[test, expected_failure(abort_code = release_license::EWrongRelease)]
fun authorize_rejects_another_release() {
    let mut ts = begin();
    let (mut recording, recording_cap) = new_recording(&mut ts);
    let (other, _other_cap) = new_release(&mut ts, vector[object::id(&recording)]);
    let (_release, _cap, mut license) = licensed(&mut ts, vector[10_000]);
    release_license::authorize(
        &mut license,
        &mut recording,
        &recording_cap,
        &other,
        splits(vector[10_000]),
    );
    abort
}

#[test, expected_failure(abort_code = release_license::EAuthorizationNotFound)]
fun revoking_a_missing_authorization_aborts() {
    let mut ts = begin();
    let (mut recordings, caps, _release, _cap, mut license) = licensed_recordings(
        &mut ts,
        vector[10_000],
    );
    revoke_track(&mut license, &mut recordings, &caps, 0);
    abort
}

#[test, expected_failure(abort_code = release_license::EAuthorizationNotFound)]
fun revoking_twice_aborts() {
    let mut ts = begin();
    let (mut recordings, caps, release, _cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    revoke_track(&mut license, &mut recordings, &caps, 0);
    revoke_track(&mut license, &mut recordings, &caps, 0);
    abort
}

// === Forwarding ===

#[test]
fun uneven_splits_are_floored_with_a_remainder() {
    let (values, remainders) = forward(vector[1_000, 3_333, 5_667], 100);
    assert_eq!(values, vector[vector[10, 33, 56]]);
    assert_eq!(remainders, vector[1]);
}

#[test]
fun an_exact_split_leaves_no_remainder() {
    let (values, remainders) = forward(vector[2_500, 2_500, 5_000], 400);
    assert_eq!(values, vector[vector[100, 100, 200]]);
    assert_eq!(remainders, vector[0]);
}

#[test]
fun a_track_below_one_unit_is_skipped() {
    let (values, remainders) = forward(vector[1, 9_999], 10);
    assert_eq!(values, vector[vector[0, 9]]);
    assert_eq!(remainders, vector[1]);
}

#[test]
fun revenue_below_one_unit_for_every_track_emits_nothing() {
    let (values, remainders) = forward(vector[3_333, 3_333, 3_334], 2);
    assert_eq!(values, vector[]);
    assert_eq!(remainders, vector[]);
}

#[test]
fun zero_revenue_emits_nothing() {
    let mut ts = begin();
    let (release, cap, license) = licensed(&mut ts, vector[5_000, 5_000]);
    let events_before = event::num_events();
    release_license::forward(&license, &release, balance::zero<USD>());
    assert_eq!(event::num_events(), events_before);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun a_single_track_gets_everything() {
    let (values, remainders) = forward(vector[10_000], 10_001);
    assert_eq!(values, vector[vector[10_001]]);
    assert_eq!(remainders, vector[0]);
}

#[test]
fun u64_max_revenue_does_not_overflow() {
    let (values, remainders) = forward(vector[5_000, 4_999, 1], u64::max_value!());
    assert_eq!(
        values,
        vector[vector[9_223_372_036_854_775_807, 9_221_527_362_447_404_852, 1_844_674_407_370_955]],
    );
    assert_eq!(remainders, vector[1]);
}

#[test]
fun max_tracks_forward_by_split() {
    let n = u8::max_value!() as u64;
    let (values, remainders) = forward(full_split(n), u64::max_value!());
    let expected = vector::tabulate!(
        n,
        |i| if (i == 0) 173_399_394_292_869_785 else 71_942_301_887_467_251,
    );
    assert_eq!(values, vector[expected]);
    assert_eq!(remainders, vector[76]);
}

#[test]
fun payment_does_not_depend_on_authorization() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[2_500, 2_500, 5_000],
    );
    release_license::forward(&license, &release, balance::create_for_testing<USD>(400));
    authorize_track(&mut license, &release, &mut recordings, &caps, 2);
    release_license::forward(&license, &release, balance::create_for_testing<USD>(400));
    revoke_track(&mut license, &mut recordings, &caps, 2);
    release_license::forward(&license, &release, balance::create_for_testing<USD>(400));
    let expected = vector[100, 100, 200];
    assert_eq!(forwarded(), vector[expected, expected, expected]);
    destroy(recordings);
    destroy(caps);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun forward_emits_its_payload() {
    let mut ts = begin();
    let (release, cap, license) = licensed(&mut ts, vector[6_667, 3_333]);
    release_license::forward(&license, &release, balance::create_for_testing<USD>(11));
    let events = events_by_type<ReleaseRevenueForwardedEvent<USD>>();
    assert_eq!(events.length(), 1);
    let (
        release_id,
        license_id,
        values,
        remainder,
    ) = release_license::release_revenue_forwarded_fields_for_testing(
        &events[0],
    );
    assert_eq!(release_id, object::id(&release));
    assert_eq!(license_id, object::id(&license));
    assert_eq!(values, vector[7, 3]);
    assert_eq!(remainder, 1);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test, expected_failure(abort_code = release_license::EWrongRelease)]
fun forward_rejects_another_release() {
    let mut ts = begin();
    let (_release, _cap, license) = licensed(&mut ts, vector[10_000]);
    let (other, _other_cap, _other_license) = licensed(&mut ts, vector[10_000]);
    release_license::forward(&license, &other, balance::create_for_testing<USD>(1));
    abort
}

// === Collecting ===

#[test]
fun redeem_with_nothing_settled_does_nothing() {
    let mut ts = begin();
    let (release, cap, mut license) = licensed(&mut ts, vector[1_000, 2_000, 7_000]);
    next_tx_at(&mut ts, ARTIST, 1_000);
    let root = ts.take_shared<AccumulatorRoot>();
    let events_before = event::num_events();
    assert_eq!(release_license::redeem_and_forward<USD>(&mut license, &release, &root), 0);
    assert_eq!(event::num_events(), events_before);
    test_scenario::return_shared(root);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun redeeming_the_same_currency_twice_in_one_millisecond_returns_zero_the_second_time() {
    let mut ts = begin();
    let (release, cap, mut license) = licensed(&mut ts, vector[10_000]);
    next_tx_at(&mut ts, ARTIST, 1_000);
    let root = ts.take_shared<AccumulatorRoot>();
    let events_before = event::num_events();
    assert!(license.redeemed_at_ms_for_testing<USD>().is_none());
    assert_eq!(release_license::redeem_and_forward<USD>(&mut license, &release, &root), 0);
    assert_eq!(license.redeemed_at_ms_for_testing<USD>(), option::some(1_000));
    assert_eq!(release_license::redeem_and_forward<USD>(&mut license, &release, &root), 0);
    assert_eq!(license.redeemed_at_ms_for_testing<USD>(), option::some(1_000));
    assert_eq!(event::num_events(), events_before);
    test_scenario::return_shared(root);
    next_tx_at(&mut ts, ARTIST, 1_005);
    let root = ts.take_shared<AccumulatorRoot>();
    let events_before = event::num_events();
    assert_eq!(release_license::redeem_and_forward<USD>(&mut license, &release, &root), 0);
    assert_eq!(license.redeemed_at_ms_for_testing<USD>(), option::some(1_005));
    assert_eq!(release_license::redeem_and_forward<USD>(&mut license, &release, &root), 0);
    assert_eq!(license.redeemed_at_ms_for_testing<USD>(), option::some(1_005));
    assert_eq!(event::num_events(), events_before);
    test_scenario::return_shared(root);
    ts.next_tx(ARTIST);
    let root = ts.take_shared<AccumulatorRoot>();
    let events_before = event::num_events();
    assert_eq!(release_license::redeem_and_forward<USD>(&mut license, &release, &root), 0);
    assert_eq!(license.redeemed_at_ms_for_testing<USD>(), option::some(1_006));
    assert_eq!(event::num_events(), events_before);
    test_scenario::return_shared(root);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun redeeming_two_currencies_in_one_millisecond_stamps_each() {
    let mut ts = begin();
    let (release, cap, mut license) = licensed(&mut ts, vector[10_000]);
    next_tx_at(&mut ts, ARTIST, 1_000);
    let root = ts.take_shared<AccumulatorRoot>();
    assert!(license.redeemed_at_ms_for_testing<EUR>().is_none());
    assert_eq!(release_license::redeem_and_forward<USD>(&mut license, &release, &root), 0);
    assert_eq!(license.redeemed_at_ms_for_testing<USD>(), option::some(1_000));
    assert!(license.redeemed_at_ms_for_testing<EUR>().is_none());
    assert_eq!(release_license::redeem_and_forward<EUR>(&mut license, &release, &root), 0);
    assert_eq!(license.redeemed_at_ms_for_testing<USD>(), option::some(1_000));
    assert_eq!(license.redeemed_at_ms_for_testing<EUR>(), option::some(1_000));
    test_scenario::return_shared(root);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test, expected_failure(abort_code = release_license::EWrongRelease)]
fun redeem_rejects_another_release_before_the_stamp_check() {
    let mut ts = begin();
    let (_release, _cap, mut license) = licensed(&mut ts, vector[10_000]);
    let (other, _other_cap, _other_license) = licensed(&mut ts, vector[10_000]);
    ts.next_tx(ARTIST);
    let root = ts.take_shared<AccumulatorRoot>();
    release_license::redeem_and_forward<USD>(&mut license, &other, &root);
    abort
}

#[test]
fun received_coins_are_combined_and_forwarded() {
    let mut ts = begin();
    let (release, cap, mut license) = licensed(&mut ts, vector[7_500, 2_500]);
    let coin_a = coin::mint_for_testing<USD>(6_000, ts.ctx());
    let coin_b = coin::mint_for_testing<USD>(4_001, ts.ctx());
    let coin_ids = vector[object::id(&coin_a), object::id(&coin_b)];
    transfer::public_transfer(coin_a, object::id(&license).to_address());
    transfer::public_transfer(coin_b, object::id(&license).to_address());
    ts.next_tx(ARTIST);
    let coins = coin_ids.map!(|id| test_scenario::receiving_ticket_by_id<Coin<USD>>(id));
    assert_eq!(release_license::receive_and_forward(&mut license, &release, coins), 10_001);
    assert_eq!(forwarded(), vector[vector[7_500, 2_500]]);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test, expected_failure(abort_code = release_license::EWrongRelease)]
fun receive_rejects_another_release() {
    let mut ts = begin();
    let (_release, _cap, mut license) = licensed(&mut ts, vector[10_000]);
    let (other, _other_cap, _other_license) = licensed(&mut ts, vector[10_000]);
    release_license::receive_and_forward<USD>(&mut license, &other, vector[]);
    abort
}

#[test]
fun empty_receive_does_nothing() {
    let mut ts = begin();
    let (release, cap, mut license) = licensed(&mut ts, vector[10_000]);
    let events_before = event::num_events();
    assert_eq!(release_license::receive_and_forward<USD>(&mut license, &release, vector[]), 0);
    assert_eq!(event::num_events(), events_before);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

// === Authorization: wrong recording cap ===

#[test, expected_failure(abort_code = recording::EUnauthorized)]
fun authorize_wrong_recording_cap_aborts() {
    let mut ts = begin();
    let (mut recordings, caps, release, release_cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    let splits = splits(vector[5_000, 5_000]);
    license.authorize(&mut recordings[0], &caps[1], &release, splits);
    destroy(recordings);
    destroy(caps);
    destroy(release);
    destroy(release_cap);
    destroy(license);
    ts.end();
}

#[test, expected_failure(abort_code = recording::EUnauthorized)]
fun revoke_wrong_recording_cap_aborts() {
    let mut ts = begin();
    let (mut recordings, caps, release, release_cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    let splits = splits(vector[5_000, 5_000]);
    license.authorize(&mut recordings[0], &caps[0], &release, splits);
    license.revoke(&mut recordings[0], &caps[1]);
    destroy(recordings);
    destroy(caps);
    destroy(release);
    destroy(release_cap);
    destroy(license);
    ts.end();
}

// === Recording Authorization Count (MISO-HIGH-04) ===

#[test]
fun recording_authorization_count_tracks_multiple_releases_and_revokes() {
    let mut ts = begin();
    let (mut recording, recording_cap) = new_recording(&mut ts);
    assert!(!release_license::has_any_release_authorization(&recording));
    assert_eq!(release_license::release_authorization_count(&recording), 0);

    let other_id = id_of(ts.ctx().fresh_object_address());
    let (mut release_a, cap_a) = new_release(&mut ts, vector[object::id(&recording), other_id]);
    let (mut release_b, cap_b) = new_release(&mut ts, vector[object::id(&recording), other_id]);
    let mut license_a = release_license::new(
        &mut release_a,
        &cap_a,
        splits(vector[5_000, 5_000]),
    );
    let mut license_b = release_license::new(
        &mut release_b,
        &cap_b,
        splits(vector[5_000, 5_000]),
    );

    release_license::authorize(
        &mut license_a,
        &mut recording,
        &recording_cap,
        &release_a,
        splits(vector[5_000, 5_000]),
    );
    assert!(release_license::has_any_release_authorization(&recording));
    assert_eq!(release_license::release_authorization_count(&recording), 1);

    release_license::authorize(
        &mut license_b,
        &mut recording,
        &recording_cap,
        &release_b,
        splits(vector[5_000, 5_000]),
    );
    assert!(release_license::has_any_release_authorization(&recording));
    assert_eq!(release_license::release_authorization_count(&recording), 2);

    release_license::revoke(&mut license_a, &mut recording, &recording_cap);
    assert!(release_license::has_any_release_authorization(&recording));
    assert_eq!(release_license::release_authorization_count(&recording), 1);

    release_license::revoke(&mut license_b, &mut recording, &recording_cap);
    assert!(!release_license::has_any_release_authorization(&recording));
    assert_eq!(release_license::release_authorization_count(&recording), 0);

    destroy(recording);
    destroy(recording_cap);
    destroy(license_a);
    destroy(license_b);
    destroy(release_a);
    destroy(cap_a);
    destroy(release_b);
    destroy(cap_b);
    ts.end();
}

// === Dust Starvation Prevention (MISO-MED-02) ===

#[test]
fun dust_threshold_waits_until_every_nonzero_split_receives_at_least_one_unit() {
    let mut ts = begin();
    let (release, cap, license) = licensed(&mut ts, vector[1, 9_999]);
    // 0, 10, 100, and 9_999 all give track 0 (1 bps) zero units, so redemption must wait.
    assert!(license.is_below_dust_threshold_for_testing(0));
    assert!(license.is_below_dust_threshold_for_testing(10));
    assert!(license.is_below_dust_threshold_for_testing(100));
    assert!(license.is_below_dust_threshold_for_testing(9_999));
    // At 10_000, track 0 gets 1 and track 1 gets 9_999.
    assert!(!license.is_below_dust_threshold_for_testing(10_000));
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun dust_threshold_handles_even_splits_and_zero_bps_tracks() {
    let mut ts = begin();
    let (release_a, cap_a, license_a) = licensed(&mut ts, vector[3_333, 3_333, 3_334]);
    assert!(license_a.is_below_dust_threshold_for_testing(0));
    assert!(license_a.is_below_dust_threshold_for_testing(2));
    // 3 * 3_333 / 10_000 == 0, while 3 * 3_334 / 10_000 == 1 -> must still wait!
    assert!(license_a.is_below_dust_threshold_for_testing(3));
    assert!(!license_a.is_below_dust_threshold_for_testing(4));

    let (release_b, cap_b, license_b) = licensed(&mut ts, vector[0, 10_000, 0]);
    assert!(license_b.is_below_dust_threshold_for_testing(0));
    assert!(!license_b.is_below_dust_threshold_for_testing(1));
    assert!(!license_b.is_below_dust_threshold_for_testing(100));

    destroy(license_a);
    destroy(release_a);
    destroy(cap_a);
    destroy(license_b);
    destroy(release_b);
    destroy(cap_b);
    ts.end();
}

// === Approved Distributors (MISO-MED-07) ===

#[test]
fun approve_and_remove_distributor_round_trip() {
    let mut ts = begin();
    let (release, cap, mut license) = licensed(&mut ts, vector[5_000, 5_000]);
    assert!(license.approved_distributors().is_empty());
    assert!(!license.is_distributor_approved<DistributorA>());

    license.approve_distributor<DistributorA>(&cap);
    assert!(license.is_distributor_approved<DistributorA>());
    assert!(!license.is_distributor_approved<DistributorB>());
    assert_eq!(license.approved_distributors().length(), 1);
    assert!(license.approved_distributors().contains(&type_name::with_defining_ids<DistributorA>()));

    let approved = events_by_type<ReleaseLicenseDistributorApprovedEvent<DistributorA>>();
    assert_eq!(approved.length(), 1);
    let (
        release_id,
        license_id,
    ) = release_license::release_license_distributor_approved_fields_for_testing(&approved[0]);
    assert_eq!(release_id, object::id(&release));
    assert_eq!(license_id, object::id(&license));

    license.remove_distributor<DistributorA>(&cap);
    assert!(!license.is_distributor_approved<DistributorA>());
    assert!(license.approved_distributors().is_empty());

    let removed = events_by_type<ReleaseLicenseDistributorRemovedEvent<DistributorA>>();
    assert_eq!(removed.length(), 1);
    let (
        release_id,
        license_id,
    ) = release_license::release_license_distributor_removed_fields_for_testing(&removed[0]);
    assert_eq!(release_id, object::id(&release));
    assert_eq!(license_id, object::id(&license));

    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test]
fun distributors_unlock_again_when_every_authorization_is_revoked() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    revoke_track(&mut license, &mut recordings, &caps, 0);
    license.approve_distributor<DistributorA>(&cap);
    assert!(license.is_distributor_approved<DistributorA>());
    destroy(recordings);
    destroy(caps);
    destroy(license);
    destroy(release);
    destroy(cap);
    ts.end();
}

#[test, expected_failure(abort_code = release_license::ESplitsLocked)]
fun approve_distributor_locks_at_the_first_authorization() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    license.approve_distributor<DistributorA>(&cap);
    abort
}

#[test, expected_failure(abort_code = release_license::ESplitsLocked)]
fun remove_distributor_locks_at_the_first_authorization() {
    let mut ts = begin();
    let (mut recordings, caps, release, cap, mut license) = licensed_recordings(
        &mut ts,
        vector[5_000, 5_000],
    );
    license.approve_distributor<DistributorA>(&cap);
    authorize_track(&mut license, &release, &mut recordings, &caps, 0);
    license.remove_distributor<DistributorA>(&cap);
    abort
}

#[test, expected_failure(abort_code = release_license::EDistributorAlreadyApproved)]
fun approve_distributor_twice_aborts() {
    let mut ts = begin();
    let (_release, cap, mut license) = licensed(&mut ts, vector[10_000]);
    license.approve_distributor<DistributorA>(&cap);
    license.approve_distributor<DistributorA>(&cap);
    abort
}

#[test, expected_failure(abort_code = release_license::EDistributorNotApproved)]
fun remove_unapproved_distributor_aborts() {
    let mut ts = begin();
    let (_release, cap, mut license) = licensed(&mut ts, vector[10_000]);
    license.remove_distributor<DistributorA>(&cap);
    abort
}

#[test, expected_failure(abort_code = release_license::EUnauthorized)]
fun foreign_cap_cannot_approve_distributor() {
    let mut ts = begin();
    let (_release, _cap, mut license) = licensed(&mut ts, vector[10_000]);
    let (_other, other_cap, _other_license) = licensed(&mut ts, vector[10_000]);
    license.approve_distributor<DistributorA>(&other_cap);
    abort
}

#[test, expected_failure(abort_code = release_license::EUnauthorized)]
fun foreign_cap_cannot_remove_distributor() {
    let mut ts = begin();
    let (_release, cap, mut license) = licensed(&mut ts, vector[10_000]);
    license.approve_distributor<DistributorA>(&cap);
    let (_other, other_cap, _other_license) = licensed(&mut ts, vector[10_000]);
    license.remove_distributor<DistributorA>(&other_cap);
    abort
}

#[test]
fun direct_forward_and_redemption_use_different_minimums() {
    let weights = vector[2_000u16, 3_000, 5_000];
    let mut ts = begin();
    let (release, cap, license) = licensed(&mut ts, weights);
    release_license::forward(&license, &release, balance::create_for_testing<USD>(4));
    let events = events_by_type<ReleaseRevenueForwardedEvent<USD>>();
    assert_eq!(events.length(), 1);
    let (_, _, values, remainder) = release_license::release_revenue_forwarded_fields_for_testing(
        &events[0],
    );
    assert_eq!(values, vector[0, 1, 2]);
    assert_eq!(remainder, 1);
    assert!(license.is_below_dust_threshold_for_testing(4));
    assert!(!license.is_below_dust_threshold_for_testing(5));
    destroy(license);
    destroy(cap);
    destroy(release);
    ts.end();
}
