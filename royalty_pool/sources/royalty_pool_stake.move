// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module royalty_pool::royalty_pool_stake;

use share::share::Share;
use sui::{event::emit, vec_map::{Self, VecMap}};

// === Errors ===

const EZeroShares: u64 = 0;
const EPoolsRegistered: u64 = 1;

// === Structs ===

public struct RoyaltyPoolStake has key, store {
    id: UID,
    shares: Share,
    registrations: VecMap<ID, u256>,
}

// === Events ===

public struct RoyaltyPoolStakeCreatedEvent has copy, drop {
    stake_id: ID,
    issuance_id: ID,
    shares: u64,
}

public struct RoyaltyPoolStakeDestroyedEvent has copy, drop {
    stake_id: ID,
    issuance_id: ID,
    shares: u64,
}

// === Public Functions ===

public fun new(shares: Share, ctx: &mut TxContext): RoyaltyPoolStake {
    let amount = shares.value();
    assert!(amount > 0, EZeroShares);
    let issuance_id = shares.issuance_id();
    let stake = RoyaltyPoolStake { id: object::new(ctx), shares, registrations: vec_map::empty() };
    emit(RoyaltyPoolStakeCreatedEvent {
        stake_id: stake.id.to_inner(),
        issuance_id,
        shares: amount,
    });
    stake
}

public fun destroy(self: RoyaltyPoolStake): Share {
    let RoyaltyPoolStake { id, shares, registrations } = self;
    assert!(registrations.is_empty(), EPoolsRegistered);
    emit(RoyaltyPoolStakeDestroyedEvent {
        stake_id: id.to_inner(),
        issuance_id: shares.issuance_id(),
        shares: shares.value(),
    });
    id.delete();
    shares
}

// === View Functions ===

public fun issuance_id(self: &RoyaltyPoolStake): ID {
    self.shares.issuance_id()
}

public fun value(self: &RoyaltyPoolStake): u64 {
    self.shares.value()
}

public fun has_registration(self: &RoyaltyPoolStake, pool_id: ID): bool {
    self.registrations.contains(&pool_id)
}

public fun pool_ids(self: &RoyaltyPoolStake): vector<ID> {
    self.registrations.keys()
}

// === Package Functions ===

public(package) fun registrations(self: &RoyaltyPoolStake): &VecMap<ID, u256> {
    &self.registrations
}

public(package) fun registrations_mut(self: &mut RoyaltyPoolStake): &mut VecMap<ID, u256> {
    &mut self.registrations
}

// === Test Functions ===

#[test_only]
public fun registration_debt_for_testing(self: &RoyaltyPoolStake, pool_id: ID): u256 {
    self.registrations[&pool_id]
}

#[test_only]
public fun royalty_pool_stake_created_fields_for_testing(
    event: &RoyaltyPoolStakeCreatedEvent,
): (ID, ID, u64) {
    (event.stake_id, event.issuance_id, event.shares)
}

#[test_only]
public fun royalty_pool_stake_destroyed_fields_for_testing(
    event: &RoyaltyPoolStakeDestroyedEvent,
): (ID, ID, u64) {
    (event.stake_id, event.issuance_id, event.shares)
}
