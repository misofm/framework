// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module royalty_grant::royalty_grant;

use bps::bps::{Self, BPS};
use royalty_pool::{royalty_pool::RoyaltyPool, royalty_pool_stake::RoyaltyPoolStake};
use sui::{accumulator::AccumulatorRoot, balance::Balance, clock, derived_object, event::emit};

// === Errors ===

const EZeroRecipientShare: u64 = 0;
const EZeroRepaymentValue: u64 = 1;
const EZeroDuration: u64 = 2;
const ENoTerms: u64 = 3;
const EStakeRegistered: u64 = 4;
const EUnauthorized: u64 = 5;
const ENotReclaimable: u64 = 6;
const ENoRepaymentValue: u64 = 7;
const EWrongBuyout: u64 = 8;
const EAlreadyReclaimable: u64 = 9;
const ENotPending: u64 = 10;
const ENotActive: u64 = 11;
const ENotRecipient: u64 = 12;
const EPendingRoyalties: u64 = 13;
const EWrongPool: u64 = 14;

// === Structs ===

public enum GrantState has copy, drop, store {
    Pending,
    Active {
        activated_at_ms: u64,
        ends_at_ms: Option<u64>,
    },
    Ended {
        ended_at_ms: u64,
    },
}

public struct RoyaltyGrant<phantom Currency> has key {
    id: UID,
    pool_id: ID,
    stake: RoyaltyPoolStake,
    owner: address,
    recipient: address,
    recipient_share: BPS,
    repayment_value: Option<u64>,
    repaid_value: u64,
    remainder: u16,
    duration_ms: Option<u64>,
    state: GrantState,
}

public struct RoyaltyGrantOwnerCap has key, store {
    id: UID,
    grant_id: ID,
}

public struct RoyaltyGrantRecipientCap has key, store {
    id: UID,
    grant_id: ID,
}

public struct RoyaltyGrantTerms has copy, drop, store {
    recipient_share: BPS,
    repayment_value: Option<u64>,
    duration_ms: Option<u64>,
}

public struct RoyaltyGrantOwnerCapKey() has copy, drop, store;

public struct RoyaltyGrantRecipientCapKey() has copy, drop, store;

// === Events ===

public struct RoyaltyGrantCreatedEvent<phantom Currency> has copy, drop {
    grant_id: ID,
    stake_id: ID,
    pool_id: ID,
    shares: u64,
    owner: address,
    recipient: address,
    recipient_share_bps: u16,
    repayment_value: Option<u64>,
    duration_ms: Option<u64>,
}

public struct RoyaltyGrantActivatedEvent has copy, drop {
    grant_id: ID,
    recipient: address,
    activated_at_ms: u64,
    ends_at_ms: Option<u64>,
}

public struct RoyaltyGrantSweptEvent<phantom Currency> has copy, drop {
    grant_id: ID,
    pool_id: ID,
    recipient: address,
    recipient_value: u64,
    owner: address,
    owner_value: u64,
    repaid_value: u64,
}

public struct RoyaltyGrantBoughtOutEvent has copy, drop {
    grant_id: ID,
    recipient: address,
    value: u64,
}

public struct RoyaltyGrantCancelledEvent has copy, drop {
    grant_id: ID,
    stake_id: ID,
}

public struct RoyaltyGrantReclaimedEvent has copy, drop {
    grant_id: ID,
    stake_id: ID,
}

public struct RoyaltyGrantEndedEvent has copy, drop {
    grant_id: ID,
    ended_at_ms: u64,
}

public struct RoyaltyGrantWaivedEvent has copy, drop {
    grant_id: ID,
    ended_at_ms: u64,
}

public struct RoyaltyGrantOwnerSetEvent has copy, drop {
    grant_id: ID,
    owner: address,
}

public struct RoyaltyGrantRecipientSetEvent has copy, drop {
    grant_id: ID,
    recipient: address,
}

// === Method Aliases ===

public use fun royalty_grant_owner_cap_grant_id as RoyaltyGrantOwnerCap.grant_id;
public use fun royalty_grant_recipient_cap_grant_id as RoyaltyGrantRecipientCap.grant_id;
public use fun royalty_grant_terms_recipient_share as RoyaltyGrantTerms.recipient_share;
public use fun royalty_grant_terms_repayment_value as RoyaltyGrantTerms.repayment_value;
public use fun royalty_grant_terms_duration_ms as RoyaltyGrantTerms.duration_ms;

// === Public Functions ===

public fun new<Currency>(
    pool: &mut RoyaltyPool<Currency>,
    mut stake: RoyaltyPoolStake,
    owner: address,
    recipient: address,
    terms: RoyaltyGrantTerms,
    root: &AccumulatorRoot,
    ctx: &mut TxContext,
): (RoyaltyGrant<Currency>, RoyaltyGrantOwnerCap) {
    assert!(stake.pool_ids().is_empty(), EStakeRegistered);
    pool.register_stake(&mut stake, root);
    let pool_id = object::id(pool);
    let RoyaltyGrantTerms { recipient_share, repayment_value, duration_ms } = terms;
    let mut id = object::new(ctx);
    let grant_id = id.to_inner();
    let owner_cap = RoyaltyGrantOwnerCap {
        id: derived_object::claim(&mut id, RoyaltyGrantOwnerCapKey()),
        grant_id,
    };
    emit(RoyaltyGrantCreatedEvent<Currency> {
        grant_id,
        stake_id: object::id(&stake),
        pool_id,
        shares: stake.value(),
        owner,
        recipient,
        recipient_share_bps: recipient_share.value(),
        repayment_value,
        duration_ms,
    });
    let grant = RoyaltyGrant {
        id,
        pool_id,
        stake,
        owner,
        recipient,
        recipient_share,
        repayment_value,
        repaid_value: 0,
        remainder: 0,
        duration_ms,
        state: GrantState::Pending,
    };
    (grant, owner_cap)
}

public fun new_active<Currency>(
    pool: &mut RoyaltyPool<Currency>,
    stake: RoyaltyPoolStake,
    owner: address,
    recipient: address,
    terms: RoyaltyGrantTerms,
    root: &AccumulatorRoot,
    ctx: &mut TxContext,
): (RoyaltyGrant<Currency>, RoyaltyGrantOwnerCap, RoyaltyGrantRecipientCap) {
    let (mut grant, owner_cap) = new(pool, stake, owner, recipient, terms, root, ctx);
    let recipient_cap = grant.start();
    (grant, owner_cap, recipient_cap)
}

public fun activate<Currency>(
    self: &mut RoyaltyGrant<Currency>,
    pool: &mut RoyaltyPool<Currency>,
    root: &AccumulatorRoot,
    ctx: &mut TxContext,
): RoyaltyGrantRecipientCap {
    assert!(object::id(pool) == self.pool_id, EWrongPool);
    assert!(self.is_pending(), ENotPending);
    assert!(ctx.sender() == self.recipient, ENotRecipient);
    pool.settle(root);
    assert!(pool.pending_royalties(&self.stake) == 0, EPendingRoyalties);
    self.start()
}

public fun share<Currency>(self: RoyaltyGrant<Currency>) {
    transfer::share_object(self);
}

public fun sweep<Currency>(
    self: &mut RoyaltyGrant<Currency>,
    pool: &mut RoyaltyPool<Currency>,
    root: &AccumulatorRoot,
): u64 {
    let pool_id = object::id(pool);
    assert!(pool_id == self.pool_id, EWrongPool);
    let grant_id = object::id(self);
    pool.settle(root);
    let mut royalties = pool.claim_royalties(&mut self.stake);
    let value = royalties.value();
    if (value == 0) {
        royalties.destroy_zero();
        if (self.is_expired()) self.end();
        return 0
    };
    let (recipient_value, should_end) = match (self.state) {
        GrantState::Active { ends_at_ms, .. } => {
            let recipient_value = self
                .accrue(value)
                .min(self.remaining_value().destroy_or!(value));
            if (self.repayment_value.is_some()) {
                self.repaid_value = self.repaid_value + recipient_value;
            };
            let repaid = self.repayment_value.is_some_and!(|v| self.repaid_value == *v);
            let expired = ends_at_ms.is_some_and!(|e| clock::borrow().timestamp_ms() >= *e);
            (recipient_value, repaid || expired)
        },
        GrantState::Pending | GrantState::Ended { .. } => (0, false),
    };
    let owner_value = value - recipient_value;
    if (recipient_value > 0) royalties.split(recipient_value).send_funds(self.recipient);
    if (owner_value > 0) royalties.send_funds(self.owner) else royalties.destroy_zero();
    emit(RoyaltyGrantSweptEvent<Currency> {
        grant_id,
        pool_id,
        recipient: self.recipient,
        recipient_value,
        owner: self.owner,
        owner_value,
        repaid_value: self.repaid_value,
    });
    if (should_end) self.end();
    value
}

public fun buyout<Currency>(self: &mut RoyaltyGrant<Currency>, payment: Balance<Currency>) {
    assert!(!self.is_pending(), ENotActive);
    assert!(!self.is_reclaimable(), EAlreadyReclaimable);
    let value = payment.value();
    assert!(value == self.remaining_value().destroy_or!(abort ENoRepaymentValue), EWrongBuyout);
    payment.send_funds(self.recipient);
    self.repaid_value = *self.repayment_value.borrow();
    emit(RoyaltyGrantBoughtOutEvent {
        grant_id: object::id(self),
        recipient: self.recipient,
        value,
    });
    self.end();
}

public fun destroy_recipient_cap(cap: RoyaltyGrantRecipientCap) {
    let RoyaltyGrantRecipientCap { id, grant_id: _ } = cap;
    id.delete();
}

public fun new_terms(
    recipient_share: BPS,
    repayment_value: Option<u64>,
    duration_ms: Option<u64>,
): RoyaltyGrantTerms {
    assert!(!recipient_share.is_zero(), EZeroRecipientShare);
    assert!(
        repayment_value.is_none_or!(|repayment_value| *repayment_value > 0),
        EZeroRepaymentValue,
    );
    assert!(duration_ms.is_none_or!(|duration_ms| *duration_ms > 0), EZeroDuration);
    assert!(repayment_value.is_some() || duration_ms.is_some(), ENoTerms);
    RoyaltyGrantTerms { recipient_share, repayment_value, duration_ms }
}

// === View Functions ===

public fun pool_id<Currency>(self: &RoyaltyGrant<Currency>): ID {
    self.pool_id
}

public fun stake<Currency>(self: &RoyaltyGrant<Currency>): &RoyaltyPoolStake {
    &self.stake
}

public fun owner<Currency>(self: &RoyaltyGrant<Currency>): address {
    self.owner
}

public fun recipient<Currency>(self: &RoyaltyGrant<Currency>): address {
    self.recipient
}

public fun recipient_share<Currency>(self: &RoyaltyGrant<Currency>): BPS {
    self.recipient_share
}

public fun repayment_value<Currency>(self: &RoyaltyGrant<Currency>): Option<u64> {
    self.repayment_value
}

public fun repaid_value<Currency>(self: &RoyaltyGrant<Currency>): u64 {
    self.repaid_value
}

public fun remaining_value<Currency>(self: &RoyaltyGrant<Currency>): Option<u64> {
    self.repayment_value.map_ref!(|repayment_value| *repayment_value - self.repaid_value)
}

public fun duration_ms<Currency>(self: &RoyaltyGrant<Currency>): Option<u64> {
    self.duration_ms
}

public fun state<Currency>(self: &RoyaltyGrant<Currency>): &GrantState {
    &self.state
}

public fun is_pending<Currency>(self: &RoyaltyGrant<Currency>): bool {
    match (self.state) {
        GrantState::Pending => true,
        _ => false,
    }
}

public fun is_active<Currency>(self: &RoyaltyGrant<Currency>): bool {
    match (self.state) {
        GrantState::Active { .. } => true,
        _ => false,
    }
}

public fun is_ended<Currency>(self: &RoyaltyGrant<Currency>): bool {
    match (self.state) {
        GrantState::Ended { .. } => true,
        _ => false,
    }
}

public fun activated_at_ms<Currency>(self: &RoyaltyGrant<Currency>): Option<u64> {
    match (self.state) {
        GrantState::Active { activated_at_ms, .. } => option::some(activated_at_ms),
        _ => option::none(),
    }
}

public fun ends_at_ms<Currency>(self: &RoyaltyGrant<Currency>): Option<u64> {
    match (self.state) {
        GrantState::Active { ends_at_ms, .. } => ends_at_ms,
        _ => option::none(),
    }
}

public fun ended_at_ms<Currency>(self: &RoyaltyGrant<Currency>): Option<u64> {
    match (self.state) {
        GrantState::Ended { ended_at_ms } => option::some(ended_at_ms),
        _ => option::none(),
    }
}

public fun is_reclaimable<Currency>(self: &RoyaltyGrant<Currency>): bool {
    match (self.state) {
        GrantState::Pending => false,
        GrantState::Active { ends_at_ms, .. } => {
            ends_at_ms.is_some_and!(|ends_at_ms| clock::borrow().timestamp_ms() >= *ends_at_ms)
        },
        GrantState::Ended { .. } => true,
    }
}

public fun derive_owner_cap_address<Currency>(self: &RoyaltyGrant<Currency>): address {
    derived_object::derive_address(object::id(self), RoyaltyGrantOwnerCapKey())
}

public fun derive_recipient_cap_address<Currency>(self: &RoyaltyGrant<Currency>): address {
    derived_object::derive_address(object::id(self), RoyaltyGrantRecipientCapKey())
}

public fun royalty_grant_owner_cap_grant_id(cap: &RoyaltyGrantOwnerCap): ID {
    cap.grant_id
}

public fun royalty_grant_recipient_cap_grant_id(cap: &RoyaltyGrantRecipientCap): ID {
    cap.grant_id
}

public fun royalty_grant_terms_recipient_share(terms: &RoyaltyGrantTerms): BPS {
    terms.recipient_share
}

public fun royalty_grant_terms_repayment_value(terms: &RoyaltyGrantTerms): Option<u64> {
    terms.repayment_value
}

public fun royalty_grant_terms_duration_ms(terms: &RoyaltyGrantTerms): Option<u64> {
    terms.duration_ms
}

// === Admin Functions ===

public fun cancel<Currency>(
    self: RoyaltyGrant<Currency>,
    cap: RoyaltyGrantOwnerCap,
): RoyaltyPoolStake {
    let grant_id = object::id(&self);
    assert!(cap.grant_id == grant_id, EUnauthorized);
    assert!(self.is_pending(), ENotPending);
    let RoyaltyGrant { mut id, stake, .. } = self;
    let RoyaltyGrantOwnerCap { id: cap_id, grant_id: _ } = cap;
    emit(RoyaltyGrantCancelledEvent { grant_id, stake_id: object::id(&stake) });
    derived_object::release(&mut id, cap_id);
    id.delete();
    stake
}

public fun reclaim<Currency>(
    mut self: RoyaltyGrant<Currency>,
    cap: RoyaltyGrantOwnerCap,
    pool: &mut RoyaltyPool<Currency>,
    root: &AccumulatorRoot,
): RoyaltyPoolStake {
    let grant_id = object::id(&self);
    assert!(cap.grant_id == grant_id, EUnauthorized);
    assert!(object::id(pool) == self.pool_id, EWrongPool);
    assert!(self.is_reclaimable(), ENotReclaimable);
    self.sweep(pool, root);
    let RoyaltyGrant { mut id, stake, .. } = self;
    let RoyaltyGrantOwnerCap { id: cap_id, grant_id: _ } = cap;
    emit(RoyaltyGrantReclaimedEvent { grant_id, stake_id: object::id(&stake) });
    derived_object::release(&mut id, cap_id);
    id.delete();
    stake
}

public fun waive<Currency>(self: &mut RoyaltyGrant<Currency>, cap: &RoyaltyGrantRecipientCap) {
    let grant_id = object::id(self);
    assert!(cap.grant_id == grant_id, EUnauthorized);
    assert!(!self.is_reclaimable(), EAlreadyReclaimable);
    let ended_at_ms = clock::borrow().timestamp_ms();
    emit(RoyaltyGrantWaivedEvent { grant_id, ended_at_ms });
    self.end();
}

public fun set_owner<Currency>(
    self: &mut RoyaltyGrant<Currency>,
    cap: &RoyaltyGrantOwnerCap,
    owner: address,
) {
    let grant_id = object::id(self);
    assert!(cap.grant_id == grant_id, EUnauthorized);
    if (self.owner == owner) return;
    self.owner = owner;
    emit(RoyaltyGrantOwnerSetEvent { grant_id, owner });
}

public fun set_recipient<Currency>(
    self: &mut RoyaltyGrant<Currency>,
    cap: &RoyaltyGrantRecipientCap,
    recipient: address,
) {
    let grant_id = object::id(self);
    assert!(cap.grant_id == grant_id, EUnauthorized);
    if (self.recipient == recipient) return;
    self.recipient = recipient;
    emit(RoyaltyGrantRecipientSetEvent { grant_id, recipient });
}

// === Private Functions ===

fun start<Currency>(self: &mut RoyaltyGrant<Currency>): RoyaltyGrantRecipientCap {
    let now = clock::borrow().timestamp_ms();
    let ends_at_ms = self.duration_ms.map!(|duration_ms| now.saturating_add(duration_ms));
    self.state = GrantState::Active { activated_at_ms: now, ends_at_ms };
    let grant_id = object::id(self);
    emit(RoyaltyGrantActivatedEvent {
        grant_id,
        recipient: self.recipient,
        activated_at_ms: now,
        ends_at_ms,
    });
    RoyaltyGrantRecipientCap {
        id: derived_object::claim(&mut self.id, RoyaltyGrantRecipientCapKey()),
        grant_id,
    }
}

fun end<Currency>(self: &mut RoyaltyGrant<Currency>) {
    let ended_at_ms = clock::borrow().timestamp_ms();
    self.state = GrantState::Ended { ended_at_ms };
    emit(RoyaltyGrantEndedEvent { grant_id: object::id(self), ended_at_ms });
}

fun is_expired<Currency>(self: &RoyaltyGrant<Currency>): bool {
    match (self.state) {
        GrantState::Active { ends_at_ms, .. } => {
            ends_at_ms.is_some_and!(|ends_at_ms| clock::borrow().timestamp_ms() >= *ends_at_ms)
        },
        _ => false,
    }
}

fun accrue<Currency>(self: &mut RoyaltyGrant<Currency>, value: u64): u64 {
    let denominator = bps::max().value() as u128;
    let numerator =
        (value as u128) * (self.recipient_share.value() as u128) + (self.remainder as u128);
    self.remainder = (numerator % denominator) as u16;
    (numerator / denominator) as u64
}

// === Test Functions ===

#[test_only]
public fun derive_owner_cap_address_for_testing(grant_id: ID): address {
    derived_object::derive_address(grant_id, RoyaltyGrantOwnerCapKey())
}

#[test_only]
public fun derive_recipient_cap_address_for_testing(grant_id: ID): address {
    derived_object::derive_address(grant_id, RoyaltyGrantRecipientCapKey())
}

#[test_only]
public fun royalty_grant_created_fields_for_testing<Currency>(
    event: &RoyaltyGrantCreatedEvent<Currency>,
): (ID, ID, ID, u64, address, address, u16, Option<u64>, Option<u64>) {
    (
        event.grant_id,
        event.stake_id,
        event.pool_id,
        event.shares,
        event.owner,
        event.recipient,
        event.recipient_share_bps,
        event.repayment_value,
        event.duration_ms,
    )
}

#[test_only]
public fun royalty_grant_activated_fields_for_testing(
    event: &RoyaltyGrantActivatedEvent,
): (ID, address, u64, Option<u64>) {
    (event.grant_id, event.recipient, event.activated_at_ms, event.ends_at_ms)
}

#[test_only]
public fun royalty_grant_swept_fields_for_testing<Currency>(
    event: &RoyaltyGrantSweptEvent<Currency>,
): (ID, ID, address, u64, address, u64, u64) {
    (
        event.grant_id,
        event.pool_id,
        event.recipient,
        event.recipient_value,
        event.owner,
        event.owner_value,
        event.repaid_value,
    )
}

#[test_only]
public fun royalty_grant_bought_out_fields_for_testing(
    event: &RoyaltyGrantBoughtOutEvent,
): (ID, address, u64) {
    (event.grant_id, event.recipient, event.value)
}

#[test_only]
public fun royalty_grant_cancelled_fields_for_testing(
    event: &RoyaltyGrantCancelledEvent,
): (ID, ID) {
    (event.grant_id, event.stake_id)
}

#[test_only]
public fun royalty_grant_reclaimed_fields_for_testing(
    event: &RoyaltyGrantReclaimedEvent,
): (ID, ID) {
    (event.grant_id, event.stake_id)
}

#[test_only]
public fun royalty_grant_ended_fields_for_testing(event: &RoyaltyGrantEndedEvent): (ID, u64) {
    (event.grant_id, event.ended_at_ms)
}

#[test_only]
public fun royalty_grant_waived_fields_for_testing(event: &RoyaltyGrantWaivedEvent): (ID, u64) {
    (event.grant_id, event.ended_at_ms)
}

#[test_only]
public fun royalty_grant_owner_set_fields_for_testing(
    event: &RoyaltyGrantOwnerSetEvent,
): (ID, address) {
    (event.grant_id, event.owner)
}

#[test_only]
public fun royalty_grant_recipient_set_fields_for_testing(
    event: &RoyaltyGrantRecipientSetEvent,
): (ID, address) {
    (event.grant_id, event.recipient)
}
