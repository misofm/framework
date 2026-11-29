// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module royalty_advance::royalty_advance;

use royalty_grant::royalty_grant::{Self, RoyaltyGrant, RoyaltyGrantOwnerCap, RoyaltyGrantTerms};
use royalty_pool::{royalty_pool::RoyaltyPool, royalty_pool_stake::RoyaltyPoolStake};
use sui::{accumulator::AccumulatorRoot, balance::Balance, clock, derived_object, event::emit};

// === Errors ===

const EZeroPayment: u64 = 0;
const EZeroShares: u64 = 1;
const EExpired: u64 = 2;
const EWrongShares: u64 = 3;
const ENotExpired: u64 = 4;
const EUnauthorized: u64 = 5;
const EWrongPool: u64 = 6;

// === Structs ===

public struct RoyaltyAdvanceOffer<phantom Currency> has key {
    id: UID,
    pool_id: ID,
    payment: Balance<Currency>,
    provider: address,
    owner: address,
    shares: u64,
    terms: RoyaltyGrantTerms,
    expires_at_ms: u64,
}

public struct RoyaltyAdvanceOfferProviderCap has key, store {
    id: UID,
    offer_id: ID,
}

public struct RoyaltyAdvanceOfferProviderCapKey() has copy, drop, store;

// === Events ===

public struct RoyaltyAdvanceOfferCreatedEvent<phantom Currency> has copy, drop {
    offer_id: ID,
    pool_id: ID,
    provider: address,
    owner: address,
    value: u64,
    shares: u64,
    recipient_share_bps: u16,
    repayment_value: Option<u64>,
    duration_ms: Option<u64>,
    expires_at_ms: u64,
}

public struct RoyaltyAdvanceOfferAcceptedEvent has copy, drop {
    offer_id: ID,
    grant_id: ID,
    provider: address,
    owner: address,
    value: u64,
}

public struct RoyaltyAdvanceOfferCancelledEvent has copy, drop {
    offer_id: ID,
    provider: address,
    value: u64,
}

// === Method Aliases ===

public use fun royalty_advance_offer_provider_cap_offer_id as
    RoyaltyAdvanceOfferProviderCap.offer_id;

// === Public Functions ===

public fun new<Currency>(
    pool: &RoyaltyPool<Currency>,
    payment: Balance<Currency>,
    provider: address,
    owner: address,
    shares: u64,
    terms: RoyaltyGrantTerms,
    expires_at_ms: u64,
    ctx: &mut TxContext,
): (RoyaltyAdvanceOffer<Currency>, RoyaltyAdvanceOfferProviderCap) {
    let value = payment.value();
    assert!(value > 0, EZeroPayment);
    assert!(shares > 0, EZeroShares);
    assert!(expires_at_ms > clock::borrow().timestamp_ms(), EExpired);
    let pool_id = object::id(pool);
    let mut id = object::new(ctx);
    let offer_id = id.to_inner();
    let cap = RoyaltyAdvanceOfferProviderCap {
        id: derived_object::claim(&mut id, RoyaltyAdvanceOfferProviderCapKey()),
        offer_id,
    };
    emit(RoyaltyAdvanceOfferCreatedEvent<Currency> {
        offer_id,
        pool_id,
        provider,
        owner,
        value,
        shares,
        recipient_share_bps: terms.recipient_share().value(),
        repayment_value: terms.repayment_value(),
        duration_ms: terms.duration_ms(),
        expires_at_ms,
    });
    let offer = RoyaltyAdvanceOffer {
        id,
        pool_id,
        payment,
        provider,
        owner,
        shares,
        terms,
        expires_at_ms,
    };
    (offer, cap)
}

public fun share<Currency>(self: RoyaltyAdvanceOffer<Currency>) {
    transfer::share_object(self);
}

public fun accept<Currency>(
    self: RoyaltyAdvanceOffer<Currency>,
    pool: &mut RoyaltyPool<Currency>,
    stake: RoyaltyPoolStake,
    root: &AccumulatorRoot,
    ctx: &mut TxContext,
): (RoyaltyGrant<Currency>, RoyaltyGrantOwnerCap) {
    let RoyaltyAdvanceOffer {
        id,
        pool_id,
        payment,
        provider,
        owner,
        shares,
        terms,
        expires_at_ms,
    } = self;
    assert!(object::id(pool) == pool_id, EWrongPool);
    assert!(clock::borrow().timestamp_ms() < expires_at_ms, EExpired);
    assert!(stake.value() == shares, EWrongShares);
    let value = payment.value();
    payment.send_funds(owner);
    let (grant, owner_cap, recipient_cap) = royalty_grant::new_active(
        pool,
        stake,
        owner,
        provider,
        terms,
        root,
        ctx,
    );
    transfer::public_transfer(recipient_cap, provider);
    emit(RoyaltyAdvanceOfferAcceptedEvent {
        offer_id: id.to_inner(),
        grant_id: object::id(&grant),
        provider,
        owner,
        value,
    });
    id.delete();
    (grant, owner_cap)
}

public fun cancel_expired<Currency>(self: RoyaltyAdvanceOffer<Currency>) {
    assert!(clock::borrow().timestamp_ms() >= self.expires_at_ms, ENotExpired);
    let RoyaltyAdvanceOffer { id, payment, provider, .. } = self;
    refund_and_delete(id, payment, provider);
}

public fun destroy_provider_cap(cap: RoyaltyAdvanceOfferProviderCap) {
    let RoyaltyAdvanceOfferProviderCap { id, offer_id: _ } = cap;
    id.delete();
}

// === View Functions ===

public fun pool_id<Currency>(self: &RoyaltyAdvanceOffer<Currency>): ID {
    self.pool_id
}

public fun provider<Currency>(self: &RoyaltyAdvanceOffer<Currency>): address {
    self.provider
}

public fun owner<Currency>(self: &RoyaltyAdvanceOffer<Currency>): address {
    self.owner
}

public fun payment_value<Currency>(self: &RoyaltyAdvanceOffer<Currency>): u64 {
    self.payment.value()
}

public fun shares<Currency>(self: &RoyaltyAdvanceOffer<Currency>): u64 {
    self.shares
}

public fun terms<Currency>(self: &RoyaltyAdvanceOffer<Currency>): RoyaltyGrantTerms {
    self.terms
}

public fun expires_at_ms<Currency>(self: &RoyaltyAdvanceOffer<Currency>): u64 {
    self.expires_at_ms
}

public fun derive_provider_cap_address<Currency>(self: &RoyaltyAdvanceOffer<Currency>): address {
    derived_object::derive_address(object::id(self), RoyaltyAdvanceOfferProviderCapKey())
}

public fun royalty_advance_offer_provider_cap_offer_id(cap: &RoyaltyAdvanceOfferProviderCap): ID {
    cap.offer_id
}

// === Admin Functions ===

public fun cancel<Currency>(
    self: RoyaltyAdvanceOffer<Currency>,
    cap: RoyaltyAdvanceOfferProviderCap,
) {
    assert!(cap.offer_id == self.id.to_inner(), EUnauthorized);
    let RoyaltyAdvanceOffer { mut id, payment, provider, .. } = self;
    let RoyaltyAdvanceOfferProviderCap { id: cap_id, offer_id: _ } = cap;
    derived_object::release(&mut id, cap_id);
    refund_and_delete(id, payment, provider);
}

// === Private Functions ===

fun refund_and_delete<Currency>(id: UID, payment: Balance<Currency>, provider: address) {
    let value = payment.value();
    payment.send_funds(provider);
    emit(RoyaltyAdvanceOfferCancelledEvent { offer_id: id.to_inner(), provider, value });
    id.delete();
}

// === Test Functions ===

#[test_only]
public fun derive_provider_cap_address_for_testing(offer_id: ID): address {
    derived_object::derive_address(offer_id, RoyaltyAdvanceOfferProviderCapKey())
}

#[test_only]
public fun royalty_advance_offer_created_fields_for_testing<Currency>(
    event: &RoyaltyAdvanceOfferCreatedEvent<Currency>,
): (ID, ID, address, address, u64, u64, u16, Option<u64>, Option<u64>, u64) {
    (
        event.offer_id,
        event.pool_id,
        event.provider,
        event.owner,
        event.value,
        event.shares,
        event.recipient_share_bps,
        event.repayment_value,
        event.duration_ms,
        event.expires_at_ms,
    )
}

#[test_only]
public fun royalty_advance_offer_accepted_fields_for_testing(
    event: &RoyaltyAdvanceOfferAcceptedEvent,
): (ID, ID, address, address, u64) {
    (event.offer_id, event.grant_id, event.provider, event.owner, event.value)
}

#[test_only]
public fun royalty_advance_offer_cancelled_fields_for_testing(
    event: &RoyaltyAdvanceOfferCancelledEvent,
): (ID, address, u64) {
    (event.offer_id, event.provider, event.value)
}
