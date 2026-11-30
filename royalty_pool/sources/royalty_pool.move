// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module royalty_pool::royalty_pool;

use composition_share::composition_share;
use hikida::hikida;
use miso_music::{
    composition::{Composition, CompositionAdminCap},
    recording::{Recording, RecordingAdminCap},
    release::Release
};
use recording_share::recording_share;
use royalty_pool::royalty_pool_stake::RoyaltyPoolStake;
use share::issuance::Issuance;
use sui::{
    accumulator::AccumulatorRoot,
    balance::{Self, Balance},
    clock,
    coin::Coin,
    derived_object,
    event::emit,
    transfer::Receiving
};

// === Errors ===

const ENoStakedShares: u64 = 0;
const EStakeAlreadyRegistered: u64 = 1;
const ERegistrationNotFound: u64 = 2;
const EWrongIssuance: u64 = 3;

// === Constants ===

const PRECISION: u128 = 1_000_000_000_000_000_000;

// === Structs ===

public struct RoyaltyPool<phantom Currency> has key {
    id: UID,
    work_id: ID,
    issuance_id: ID,
    balance: Balance<Currency>,
    staked_shares: u64,
    cumulative_royalty_per_share: u256,
    remainder: u128,
    last_settled_at_ms: u64,
}

public struct RoyaltyPoolKey<phantom Currency>() has copy, drop, store;

// === Events ===

public struct RoyaltyPoolCreatedEvent<phantom Currency> has copy, drop {
    pool_id: ID,
    work_id: ID,
    issuance_id: ID,
}

public struct RoyaltyPoolStakeRegisteredEvent<phantom Currency> has copy, drop {
    pool_id: ID,
    stake_id: ID,
    shares: u64,
    staked_shares: u64,
}

public struct RoyaltyDepositedEvent<phantom Currency> has copy, drop {
    pool_id: ID,
    value: u64,
    balance: u64,
    cumulative_royalty_per_share: u256,
}

public struct RoyaltyClaimedEvent<phantom Currency> has copy, drop {
    pool_id: ID,
    stake_id: ID,
    value: u64,
    balance: u64,
}

public struct RoyaltyPoolStakeUnregisteredEvent<phantom Currency> has copy, drop {
    pool_id: ID,
    stake_id: ID,
    shares: u64,
    value: u64,
    balance: u64,
    staked_shares: u64,
}

// === Public Functions ===

public fun share<Currency>(self: RoyaltyPool<Currency>) {
    transfer::share_object(self);
}

public fun deposit<Currency>(self: &mut RoyaltyPool<Currency>, balance: Balance<Currency>) {
    let value = balance.value();
    if (value == 0) {
        balance.destroy_zero();
        return
    };
    assert!(self.staked_shares > 0, ENoStakedShares);
    self.fold(balance);
}

public fun settle<Currency>(self: &mut RoyaltyPool<Currency>, root: &AccumulatorRoot): u64 {
    let now = clock::borrow().timestamp_ms();
    if (now == self.last_settled_at_ms) return 0;
    self.last_settled_at_ms = now;
    if (self.staked_shares == 0) return 0;
    let funds = hikida::redeem_settled_balance<Currency>(&mut self.id, root);
    let value = funds.value();
    if (value == 0) {
        funds.destroy_zero();
        return 0
    };
    self.fold(funds);
    value
}

public fun receive_coins<Currency>(
    self: &mut RoyaltyPool<Currency>,
    coins: vector<Receiving<Coin<Currency>>>,
): u64 {
    let pool_address = self.id.to_address();
    hikida::receive_coins_and_send_funds(&mut self.id, coins, pool_address)
}

public fun register_stake<Currency>(
    self: &mut RoyaltyPool<Currency>,
    stake: &mut RoyaltyPoolStake,
    root: &AccumulatorRoot,
) {
    assert!(stake.issuance_id() == self.issuance_id, EWrongIssuance);
    let pool_id = self.id.to_inner();
    assert!(!stake.has_registration(pool_id), EStakeAlreadyRegistered);
    self.settle(root);
    let shares = stake.value();
    let debt = (shares as u256) * self.cumulative_royalty_per_share;
    stake.registrations_mut().insert(pool_id, debt);
    self.staked_shares = self.staked_shares + shares;
    emit(RoyaltyPoolStakeRegisteredEvent<Currency> {
        pool_id,
        stake_id: object::id(stake),
        shares,
        staked_shares: self.staked_shares,
    });
}

public fun unregister_stake<Currency>(
    self: &mut RoyaltyPool<Currency>,
    stake: &mut RoyaltyPoolStake,
    root: &AccumulatorRoot,
): Balance<Currency> {
    let pool_id = self.id.to_inner();
    assert!(stake.has_registration(pool_id), ERegistrationNotFound);
    self.settle(root);
    let (_, debt) = stake.registrations_mut().remove(&pool_id);
    let shares = stake.value();
    let owed = (shares as u256) * self.cumulative_royalty_per_share - debt;
    let value = (owed / (PRECISION as u256)) as u64;
    self.remainder = self.remainder + ((owed % (PRECISION as u256)) as u128);
    self.staked_shares = self.staked_shares - shares;
    let payout = self.balance.split(value);
    emit(RoyaltyPoolStakeUnregisteredEvent<Currency> {
        pool_id,
        stake_id: object::id(stake),
        shares,
        value,
        balance: self.balance.value(),
        staked_shares: self.staked_shares,
    });
    payout
}

public fun claim_royalties<Currency>(
    self: &mut RoyaltyPool<Currency>,
    stake: &mut RoyaltyPoolStake,
): Balance<Currency> {
    let pool_id = self.id.to_inner();
    assert!(stake.has_registration(pool_id), ERegistrationNotFound);
    let shares = stake.value();
    let debt = &mut stake.registrations_mut()[&pool_id];
    let value = royalty(shares, *debt, self.cumulative_royalty_per_share);
    if (value == 0) return balance::zero();
    *debt = *debt + (value as u256) * (PRECISION as u256);
    let payout = self.balance.split(value);
    emit(RoyaltyClaimedEvent<Currency> {
        pool_id,
        stake_id: object::id(stake),
        value,
        balance: self.balance.value(),
    });
    payout
}

// === View Functions ===

public fun pending_royalties<Currency>(
    self: &RoyaltyPool<Currency>,
    stake: &RoyaltyPoolStake,
): u64 {
    let pool_id = self.id.to_inner();
    if (!stake.has_registration(pool_id)) return 0;
    royalty(stake.value(), stake.registrations()[&pool_id], self.cumulative_royalty_per_share)
}

public fun work_id<Currency>(self: &RoyaltyPool<Currency>): ID {
    self.work_id
}

public fun issuance_id<Currency>(self: &RoyaltyPool<Currency>): ID {
    self.issuance_id
}

public fun staked_shares<Currency>(self: &RoyaltyPool<Currency>): u64 {
    self.staked_shares
}

public fun balance_value<Currency>(self: &RoyaltyPool<Currency>): u64 {
    self.balance.value()
}

public fun cumulative_royalty_per_share<Currency>(self: &RoyaltyPool<Currency>): u256 {
    self.cumulative_royalty_per_share
}

public fun last_settled_at_ms<Currency>(self: &RoyaltyPool<Currency>): u64 {
    self.last_settled_at_ms
}

public fun derive_recording_pool_address<Currency>(recording: &Recording): address {
    derived_object::derive_address(object::id(recording), RoyaltyPoolKey<Currency>())
}

public fun derive_composition_pool_address<Currency>(composition: &Composition): address {
    derived_object::derive_address(object::id(composition), RoyaltyPoolKey<Currency>())
}

public fun derive_release_recording_pool_addresses<Currency>(release: &Release): vector<address> {
    release.recording_ids().map_ref!(|recording_id| {
        derived_object::derive_address(*recording_id, RoyaltyPoolKey<Currency>())
    })
}

// === Admin Functions ===

public fun new_for_recording<Currency>(
    recording: &mut Recording,
    cap: &RecordingAdminCap,
    issuance: &Issuance,
): RoyaltyPool<Currency> {
    let work = recording.uid_mut(cap);
    assert!(recording_share::is_issuance(issuance, work.to_inner()), EWrongIssuance);
    new(work, object::id(issuance))
}

public fun new_for_composition<Currency>(
    composition: &mut Composition,
    cap: &CompositionAdminCap,
    issuance: &Issuance,
): RoyaltyPool<Currency> {
    let work = composition.uid_mut(cap);
    assert!(composition_share::is_issuance(issuance, work.to_inner()), EWrongIssuance);
    new(work, object::id(issuance))
}

// === Private Functions ===

fun new<Currency>(work: &mut UID, issuance_id: ID): RoyaltyPool<Currency> {
    let work_id = work.to_inner();
    let pool = RoyaltyPool<Currency> {
        id: derived_object::claim(work, RoyaltyPoolKey<Currency>()),
        work_id,
        issuance_id,
        balance: balance::zero(),
        staked_shares: 0,
        cumulative_royalty_per_share: 0,
        remainder: 0,
        last_settled_at_ms: 0,
    };
    emit(RoyaltyPoolCreatedEvent<Currency> {
        pool_id: object::id(&pool),
        work_id,
        issuance_id,
    });
    pool
}

fun fold<Currency>(self: &mut RoyaltyPool<Currency>, balance: Balance<Currency>) {
    let value = balance.value();
    let staked_shares = self.staked_shares as u128;
    let numerator = (value as u128) * PRECISION + self.remainder;
    self.cumulative_royalty_per_share =
        self.cumulative_royalty_per_share + ((numerator / staked_shares) as u256);
    self.remainder = numerator % staked_shares;
    self.balance.join(balance);
    emit(RoyaltyDepositedEvent<Currency> {
        pool_id: self.id.to_inner(),
        value,
        balance: self.balance.value(),
        cumulative_royalty_per_share: self.cumulative_royalty_per_share,
    });
}

fun royalty(shares: u64, debt: u256, index: u256): u64 {
    (((shares as u256) * index - debt) / (PRECISION as u256)) as u64
}

// === Test Functions ===

#[test_only]
public fun derive_address_for_testing<Currency>(work_id: ID): address {
    derived_object::derive_address(work_id, RoyaltyPoolKey<Currency>())
}

#[test_only]
public fun new_for_testing<Currency>(parent: &mut UID, issuance: &Issuance): RoyaltyPool<Currency> {
    new(parent, object::id(issuance))
}

#[test_only]
public fun remainder_for_testing<Currency>(self: &RoyaltyPool<Currency>): u128 {
    self.remainder
}

#[test_only]
public fun royalty_pool_created_fields_for_testing<Currency>(
    event: &RoyaltyPoolCreatedEvent<Currency>,
): (ID, ID, ID) {
    (event.pool_id, event.work_id, event.issuance_id)
}

#[test_only]
public fun royalty_deposited_fields_for_testing<Currency>(
    event: &RoyaltyDepositedEvent<Currency>,
): (ID, u64, u64, u256) {
    (event.pool_id, event.value, event.balance, event.cumulative_royalty_per_share)
}

#[test_only]
public fun royalty_pool_stake_registered_fields_for_testing<Currency>(
    event: &RoyaltyPoolStakeRegisteredEvent<Currency>,
): (ID, ID, u64, u64) {
    (event.pool_id, event.stake_id, event.shares, event.staked_shares)
}

#[test_only]
public fun royalty_pool_stake_unregistered_fields_for_testing<Currency>(
    event: &RoyaltyPoolStakeUnregisteredEvent<Currency>,
): (ID, ID, u64, u64, u64, u64) {
    (event.pool_id, event.stake_id, event.shares, event.value, event.balance, event.staked_shares)
}

#[test_only]
public fun royalty_claimed_fields_for_testing<Currency>(
    event: &RoyaltyClaimedEvent<Currency>,
): (ID, ID, u64, u64) {
    (event.pool_id, event.stake_id, event.value, event.balance)
}
