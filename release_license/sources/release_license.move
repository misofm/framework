// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module release_license::release_license;

use bps::bps::{Self, BPS};
use hikida::hikida;
use miso_music::{recording::{Recording, RecordingAdminCap}, release::{Release, ReleaseAdminCap}};
use royalty_pool::royalty_pool;
use std::type_name::{Self, TypeName};
use sui::{
    accumulator::AccumulatorRoot,
    balance::Balance,
    clock,
    coin::Coin,
    derived_object,
    dynamic_field as df,
    event::emit,
    transfer::Receiving,
    vec_set::{Self, VecSet}
};

// === Errors ===

const EWrongSplitCount: u64 = 0;
const ESplitNotFull: u64 = 1;
const EWrongRelease: u64 = 2;
const ERecordingNotFound: u64 = 3;
const EAuthorizationNotFound: u64 = 4;
const ELicenseAlreadyAuthorized: u64 = 5;
const ESplitsLocked: u64 = 6;
const EUnauthorized: u64 = 7;
const ERecordingAlreadyAuthorized: u64 = 8;
const ESplitsChanged: u64 = 9;
const EDistributorAlreadyApproved: u64 = 10;
const EDistributorNotApproved: u64 = 11;

// === Structs ===

public struct ReleaseLicense has key {
    id: UID,
    state: ReleaseLicenseState,
    release_id: ID,
    splits: vector<BPS>,
    distributors: VecSet<TypeName>,
}

public struct ReleaseLicenseKey() has copy, drop, store;

public struct ReleaseAuthorizationKey(ID) has copy, drop, store;

public struct ReleaseAuthorizationCountKey() has copy, drop, store;

public struct ReleaseLicenseRedeemedAtKey<phantom Currency>() has copy, drop, store;

// === Enums ===

public enum ReleaseLicenseState has copy, drop, store {
    Authorizing { authorized_recording_count: u8 },
    Authorized,
}

// === Events ===

public struct ReleaseLicenseCreatedEvent has copy, drop {
    release_id: ID,
    license_id: ID,
    splits_bps: vector<u16>,
}

public struct ReleaseLicenseSplitsSetEvent has copy, drop {
    release_id: ID,
    license_id: ID,
    splits_bps: vector<u16>,
}

public struct ReleaseLicenseDistributorApprovedEvent<phantom Distributor> has copy, drop {
    release_id: ID,
    license_id: ID,
}

public struct ReleaseLicenseDistributorRemovedEvent<phantom Distributor> has copy, drop {
    release_id: ID,
    license_id: ID,
}

public struct ReleaseAuthorizationGrantedEvent has copy, drop {
    recording_id: ID,
    release_id: ID,
    license_id: ID,
    splits_bps: vector<u16>,
    authorized_recording_count: u8,
}

public struct ReleaseLicenseAuthorizedEvent has copy, drop {
    release_id: ID,
    license_id: ID,
}

public struct ReleaseAuthorizationRevokedEvent has copy, drop {
    recording_id: ID,
    release_id: ID,
    license_id: ID,
    authorized_recording_count: u8,
}

public struct ReleaseRevenueForwardedEvent<phantom Currency> has copy, drop {
    release_id: ID,
    license_id: ID,
    values: vector<u64>,
    remainder: u64,
}

// === Public Functions ===

public fun share(self: ReleaseLicense) {
    transfer::share_object(self);
}

public fun forward<Currency>(
    self: &ReleaseLicense,
    release: &Release,
    mut revenue: Balance<Currency>,
) {
    assert!(object::id(release) == self.release_id, EWrongRelease);
    if (revenue.value() == 0) return revenue.destroy_zero();
    let pool_addresses = royalty_pool::derive_release_recording_pool_addresses<Currency>(release);
    let total_value = revenue.value();
    let values = vector::tabulate!(pool_addresses.length(), |i| {
        let value = self.splits[i].apply(total_value);
        if (value > 0) {
            revenue.split(value).send_funds(pool_addresses[i])
        };
        value
    });
    let remainder = revenue.value();
    if (remainder < total_value) {
        emit(ReleaseRevenueForwardedEvent<Currency> {
            release_id: self.release_id,
            license_id: object::id(self),
            values,
            remainder,
        });
    };
    if (remainder == 0) revenue.destroy_zero() else revenue.send_funds(self.id.to_address())
}

public fun redeem_and_forward<Currency>(
    self: &mut ReleaseLicense,
    release: &Release,
    root: &AccumulatorRoot,
): u64 {
    assert!(object::id(release) == self.release_id, EWrongRelease);
    let now = clock::borrow().timestamp_ms();
    let key = ReleaseLicenseRedeemedAtKey<Currency>();
    if (df::exists(&self.id, key)) {
        let redeemed_at_ms = df::borrow_mut(&mut self.id, key);
        if (*redeemed_at_ms == now) return 0;
        *redeemed_at_ms = now;
    } else {
        df::add(&mut self.id, key, now);
    };
    let value = hikida::settled_balance_value<Currency>(&self.id, root);
    if (is_below_dust_threshold(&self.splits, value)) return 0;
    let revenue = hikida::redeem_balance<Currency>(&mut self.id, value);
    forward(self, release, revenue);
    value
}

public fun receive_and_forward<Currency>(
    self: &mut ReleaseLicense,
    release: &Release,
    coins: vector<Receiving<Coin<Currency>>>,
): u64 {
    assert!(object::id(release) == self.release_id, EWrongRelease);
    let revenue = hikida::receive_coins_as_balance(&mut self.id, coins);
    let value = revenue.value();
    forward(self, release, revenue);
    value
}

// === View Functions ===

public fun release_id(self: &ReleaseLicense): ID {
    self.release_id
}

public fun splits(self: &ReleaseLicense): &vector<BPS> {
    &self.splits
}

public fun is_authorized(self: &ReleaseLicense): bool {
    match (&self.state) {
        ReleaseLicenseState::Authorizing { .. } => false,
        ReleaseLicenseState::Authorized => true,
    }
}

public fun authorized_recording_count(self: &ReleaseLicense): u8 {
    match (&self.state) {
        ReleaseLicenseState::Authorizing { authorized_recording_count } => {
            *authorized_recording_count
        },
        ReleaseLicenseState::Authorized => self.splits.length() as u8,
    }
}

public fun has_license(release: &Release): bool {
    derived_object::exists(release.uid(), ReleaseLicenseKey())
}

public fun derive_address(release: &Release): address {
    derived_object::derive_address(object::id(release), ReleaseLicenseKey())
}

public fun has_release_authorization(recording: &Recording, release_id: ID): bool {
    df::exists(recording.uid(), ReleaseAuthorizationKey(release_id))
}

public fun has_any_release_authorization(recording: &Recording): bool {
    df::exists(recording.uid(), ReleaseAuthorizationCountKey())
}

public fun release_authorization_count(recording: &Recording): u64 {
    let key = ReleaseAuthorizationCountKey();
    if (df::exists(recording.uid(), key)) *df::borrow(recording.uid(), key) else 0
}

public fun is_distributor_approved<Distributor>(self: &ReleaseLicense): bool {
    self.distributors.contains(&type_name::with_defining_ids<Distributor>())
}

public fun approved_distributors(self: &ReleaseLicense): &VecSet<TypeName> {
    &self.distributors
}

// === Admin Functions ===

public fun new(release: &mut Release, cap: &ReleaseAdminCap, splits: vector<BPS>): ReleaseLicense {
    let release_id = object::id(release);
    let id = derived_object::claim(release.uid_mut(cap), ReleaseLicenseKey());
    assert_splits(&splits, release.recording_ids().length());
    let license = ReleaseLicense {
        id,
        state: ReleaseLicenseState::Authorizing { authorized_recording_count: 0 },
        release_id,
        splits,
        distributors: vec_set::empty(),
    };
    emit(ReleaseLicenseCreatedEvent {
        release_id,
        license_id: object::id(&license),
        splits_bps: splits_bps(&license.splits),
    });
    license
}

public fun set_splits(self: &mut ReleaseLicense, cap: &ReleaseAdminCap, splits: vector<BPS>) {
    assert!(cap.release_id() == self.release_id, EUnauthorized);
    assert!(self.authorized_recording_count() == 0, ESplitsLocked);
    assert_splits(&splits, self.splits.length());
    if (self.splits == splits) return;
    self.splits = splits;
    emit(ReleaseLicenseSplitsSetEvent {
        release_id: self.release_id,
        license_id: object::id(self),
        splits_bps: splits_bps(&self.splits),
    });
}

public fun approve_distributor<Distributor: drop>(
    self: &mut ReleaseLicense,
    cap: &ReleaseAdminCap,
) {
    assert!(cap.release_id() == self.release_id, EUnauthorized);
    assert!(self.authorized_recording_count() == 0, ESplitsLocked);
    let distributor = type_name::with_defining_ids<Distributor>();
    assert!(!self.distributors.contains(&distributor), EDistributorAlreadyApproved);
    self.distributors.insert(distributor);
    emit(ReleaseLicenseDistributorApprovedEvent<Distributor> {
        release_id: self.release_id,
        license_id: object::id(self),
    });
}

public fun remove_distributor<Distributor: drop>(
    self: &mut ReleaseLicense,
    cap: &ReleaseAdminCap,
) {
    assert!(cap.release_id() == self.release_id, EUnauthorized);
    assert!(self.authorized_recording_count() == 0, ESplitsLocked);
    let distributor = type_name::with_defining_ids<Distributor>();
    assert!(self.distributors.contains(&distributor), EDistributorNotApproved);
    self.distributors.remove(&distributor);
    emit(ReleaseLicenseDistributorRemovedEvent<Distributor> {
        release_id: self.release_id,
        license_id: object::id(self),
    });
}

public fun authorize(
    self: &mut ReleaseLicense,
    recording: &mut Recording,
    cap: &RecordingAdminCap,
    release: &Release,
    splits: vector<BPS>,
) {
    let uid = recording.uid_mut(cap);
    let release_id = self.release_id;
    assert!(object::id(release) == release_id, EWrongRelease);
    assert!(self.splits == splits, ESplitsChanged);
    let recording_id = uid.to_inner();
    assert!(release.recording_ids().contains(&recording_id), ERecordingNotFound);
    let key = ReleaseAuthorizationKey(release_id);
    assert!(!df::exists(uid, key), ERecordingAlreadyAuthorized);
    df::add(uid, key, true);
    let count_key = ReleaseAuthorizationCountKey();
    if (df::exists(uid, count_key)) {
        let count: &mut u64 = df::borrow_mut(uid, count_key);
        *count = *count + 1;
    } else {
        df::add(uid, count_key, 1u64);
    };
    let authorized_recording_count = self.authorized_recording_count() + 1;
    emit(ReleaseAuthorizationGrantedEvent {
        recording_id,
        release_id,
        license_id: object::id(self),
        splits_bps: splits_bps(&splits),
        authorized_recording_count,
    });
    if (authorized_recording_count == self.splits.length() as u8) {
        self.state = ReleaseLicenseState::Authorized;
        emit(ReleaseLicenseAuthorizedEvent { release_id, license_id: object::id(self) });
    } else {
        self.state = ReleaseLicenseState::Authorizing { authorized_recording_count };
    }
}

public fun revoke(self: &mut ReleaseLicense, recording: &mut Recording, cap: &RecordingAdminCap) {
    let uid = recording.uid_mut(cap);
    assert!(!self.is_authorized(), ELicenseAlreadyAuthorized);
    let release_id = self.release_id;
    let recording_id = uid.to_inner();
    let key = ReleaseAuthorizationKey(release_id);
    assert!(df::exists(uid, key), EAuthorizationNotFound);
    let _: bool = df::remove(uid, key);
    let count_key = ReleaseAuthorizationCountKey();
    let count: &mut u64 = df::borrow_mut(uid, count_key);
    if (*count == 1) {
        let _: u64 = df::remove(uid, count_key);
    } else {
        *count = *count - 1;
    };
    let authorized_recording_count = self.authorized_recording_count() - 1;
    emit(ReleaseAuthorizationRevokedEvent {
        recording_id,
        release_id,
        license_id: object::id(self),
        authorized_recording_count,
    });
    self.state = ReleaseLicenseState::Authorizing { authorized_recording_count };
}

// === Private Functions ===

fun assert_splits(splits: &vector<BPS>, track_count: u64) {
    assert!(splits.length() == track_count, EWrongSplitCount);
    let total = (*splits).fold!(0u64, |total, split| total + (split.value() as u64));
    assert!(total == (bps::max().value() as u64), ESplitNotFull);
}

fun splits_bps(splits: &vector<BPS>): vector<u16> {
    splits.map_ref!(|split| (*split).value())
}

fun is_below_dust_threshold(splits: &vector<BPS>, value: u64): bool {
    splits.any!(|split| (*split).value() > 0 && (*split).apply(value) == 0)
}

// === Test Functions ===

#[test_only]
public fun is_below_dust_threshold_for_testing(self: &ReleaseLicense, value: u64): bool {
    is_below_dust_threshold(&self.splits, value)
}

#[test_only]
public fun redeemed_at_ms_for_testing<Currency>(self: &ReleaseLicense): Option<u64> {
    let key = ReleaseLicenseRedeemedAtKey<Currency>();
    if (df::exists(&self.id, key)) option::some(*df::borrow(&self.id, key)) else option::none()
}

#[test_only]
public fun release_license_created_fields_for_testing(
    event: &ReleaseLicenseCreatedEvent,
): (ID, ID, vector<u16>) {
    (event.release_id, event.license_id, event.splits_bps)
}

#[test_only]
public fun release_license_splits_set_fields_for_testing(
    event: &ReleaseLicenseSplitsSetEvent,
): (ID, ID, vector<u16>) {
    (event.release_id, event.license_id, event.splits_bps)
}

#[test_only]
public fun release_license_distributor_approved_fields_for_testing<Distributor>(
    event: &ReleaseLicenseDistributorApprovedEvent<Distributor>,
): (ID, ID) {
    (event.release_id, event.license_id)
}

#[test_only]
public fun release_license_distributor_removed_fields_for_testing<Distributor>(
    event: &ReleaseLicenseDistributorRemovedEvent<Distributor>,
): (ID, ID) {
    (event.release_id, event.license_id)
}

#[test_only]
public fun release_authorization_granted_fields_for_testing(
    event: &ReleaseAuthorizationGrantedEvent,
): (ID, ID, ID, vector<u16>, u8) {
    (
        event.recording_id,
        event.release_id,
        event.license_id,
        event.splits_bps,
        event.authorized_recording_count,
    )
}

#[test_only]
public fun release_license_authorized_fields_for_testing(
    event: &ReleaseLicenseAuthorizedEvent,
): (ID, ID) {
    (event.release_id, event.license_id)
}

#[test_only]
public fun release_authorization_revoked_fields_for_testing(
    event: &ReleaseAuthorizationRevokedEvent,
): (ID, ID, ID, u8) {
    (event.recording_id, event.release_id, event.license_id, event.authorized_recording_count)
}

#[test_only]
public fun release_revenue_forwarded_fields_for_testing<Currency>(
    event: &ReleaseRevenueForwardedEvent<Currency>,
): (ID, ID, vector<u64>, u64) {
    (event.release_id, event.license_id, event.values, event.remainder)
}
