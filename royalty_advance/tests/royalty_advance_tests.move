// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module royalty_advance::royalty_advance_tests;

use bps::bps;
use royalty_advance::royalty_advance::{
    Self,
    RoyaltyAdvanceOffer,
    RoyaltyAdvanceOfferAcceptedEvent,
    RoyaltyAdvanceOfferCancelledEvent,
    RoyaltyAdvanceOfferCreatedEvent,
    RoyaltyAdvanceOfferProviderCap,
};
use royalty_grant::royalty_grant::{
    Self,
    RoyaltyGrant,
    RoyaltyGrantCreatedEvent,
    RoyaltyGrantOwnerCap,
    RoyaltyGrantRecipientCap,
    RoyaltyGrantTerms,
};
use royalty_pool::{royalty_pool::{Self, RoyaltyPool}, royalty_pool_stake::{Self, RoyaltyPoolStake}};
use share::{issuance::{Self, Issuance}, share::Share};
use std::unit_test::{assert_eq, destroy};
use sui::{
    accumulator::{Self, AccumulatorRoot},
    balance::{Self, Balance},
    derived_object,
    event,
    test_scenario::{Self, Scenario}
};

// === Test Types ===

const OWNER: address = @0xB1;
const PROVIDER: address = @0xC1;
const STRANGER: address = @0x51;

const NOW: u64 = 1_000;
const DURATION: u64 = 10_000;
const EXPIRES_AT: u64 = 2_000;
const SHARES: u64 = 100;
const SUPPLY: u64 = 100_000_000_000_000;
const PAYMENT: u64 = 500;
const REPAYMENT_VALUE: u64 = 1_000;
const HALF: u16 = 5_000;

public struct CURRENCY() has drop;
public struct OTHER_CURRENCY() has drop;

public struct ShareSupply has key {
    id: UID,
    shares: Share,
}

// === Helpers ===

fun begin(): Scenario {
    let mut scenario = test_scenario::begin(@0x0);
    accumulator::create_for_testing(scenario.ctx());
    let mut issuer = object::new(scenario.ctx());
    let (issuance, shares) = issuance::new(&mut issuer, SUPPLY, 6);
    issuance.freeze();
    destroy(issuer);
    transfer::share_object(ShareSupply { id: object::new(scenario.ctx()), shares });
    scenario.next_tx(OWNER);
    scenario
}

fun take_root(scenario: &Scenario): AccumulatorRoot {
    scenario.take_shared<AccumulatorRoot>()
}

fun next_at(scenario: &mut Scenario, sender: address, ms: u64) {
    let rgp = scenario.ctx().reference_gas_price();
    scenario.next_with_context(test_scenario::ctx_builder_from_sender(sender)
        .set_reference_gas_price(rgp)
        .set_clock_timestamp(ms));
}

fun take_grant(scenario: &Scenario, grant_id: ID): RoyaltyGrant<CURRENCY> {
    scenario.take_shared_by_id(grant_id)
}

fun take_pool<PoolCurrency>(scenario: &Scenario, pool_id: ID): RoyaltyPool<PoolCurrency> {
    scenario.take_shared_by_id(pool_id)
}

fun take_offer(scenario: &Scenario, offer_id: ID): RoyaltyAdvanceOffer<CURRENCY> {
    scenario.take_shared_by_id(offer_id)
}

fun payment(value: u64): Balance<CURRENCY> {
    balance::create_for_testing<CURRENCY>(value)
}

fun new_stake(scenario: &mut Scenario, shares: u64): RoyaltyPoolStake {
    let mut supply = scenario.take_shared<ShareSupply>();
    let out = supply.shares.split(shares);
    test_scenario::return_shared(supply);
    royalty_pool_stake::new(out, scenario.ctx())
}

fun offer_terms(): RoyaltyGrantTerms {
    royalty_grant::new_terms(bps::new(HALF), option::some(REPAYMENT_VALUE), option::some(DURATION))
}

fun owner_cap(scenario: &Scenario, holder: address, grant_id: ID): RoyaltyGrantOwnerCap {
    scenario.take_from_address_by_id<RoyaltyGrantOwnerCap>(
        holder,
        royalty_grant::derive_owner_cap_address_for_testing(grant_id).to_id(),
    )
}

fun recipient_cap(scenario: &Scenario, holder: address, grant_id: ID): RoyaltyGrantRecipientCap {
    scenario.take_from_address_by_id<RoyaltyGrantRecipientCap>(
        holder,
        royalty_grant::derive_recipient_cap_address_for_testing(grant_id).to_id(),
    )
}

fun provider_cap(scenario: &Scenario, offer_id: ID): RoyaltyAdvanceOfferProviderCap {
    scenario.take_from_address_by_id<RoyaltyAdvanceOfferProviderCap>(
        PROVIDER,
        royalty_advance::derive_provider_cap_address_for_testing(offer_id).to_id(),
    )
}

fun new_pool<PoolCurrency>(scenario: &mut Scenario): ID {
    scenario.next_tx(STRANGER);
    let mut parent = object::new(scenario.ctx());
    let issuance = scenario.take_immutable<Issuance>();
    let pool = royalty_pool::new_for_testing<PoolCurrency>(&mut parent, &issuance);
    let pool_id = object::id(&pool);
    pool.share();
    test_scenario::return_immutable(issuance);
    destroy(parent);
    pool_id
}

fun deposit(scenario: &mut Scenario, pool_id: ID, value: u64) {
    scenario.next_tx(STRANGER);
    let mut pool = take_pool<CURRENCY>(scenario, pool_id);
    pool.deposit(payment(value));
    test_scenario::return_shared(pool);
}

fun sweep(scenario: &mut Scenario, grant_id: ID, pool_id: ID): u64 {
    scenario.next_tx(STRANGER);
    let mut grant = take_grant(scenario, grant_id);
    let mut pool = take_pool<CURRENCY>(scenario, pool_id);
    let root = take_root(scenario);
    let value = grant.sweep(&mut pool, &root);
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(grant);
    value
}

fun new_offer(
    scenario: &mut Scenario,
    pool_id: ID,
    payment_value: u64,
    shares: u64,
): (RoyaltyAdvanceOffer<CURRENCY>, RoyaltyAdvanceOfferProviderCap) {
    let pool = take_pool<CURRENCY>(scenario, pool_id);
    let (offer, cap) = royalty_advance::new<CURRENCY>(
        &pool,
        payment(payment_value),
        PROVIDER,
        OWNER,
        shares,
        offer_terms(),
        EXPIRES_AT,
        scenario.ctx(),
    );
    test_scenario::return_shared(pool);
    (offer, cap)
}

fun offer(scenario: &mut Scenario, pool_id: ID): ID {
    scenario.next_tx(PROVIDER);
    let (offer, cap) = new_offer(scenario, pool_id, PAYMENT, SHARES);
    let offer_id = object::id(&offer);
    transfer::public_transfer(cap, PROVIDER);
    offer.share();
    offer_id
}

fun accept_with(
    scenario: &mut Scenario,
    sender: address,
    offer_id: ID,
    pool_id: ID,
    shares: u64,
    ms: u64,
): ID {
    next_at(scenario, sender, ms);
    let offer = take_offer(scenario, offer_id);
    let mut pool = take_pool<CURRENCY>(scenario, pool_id);
    let stake = new_stake(scenario, shares);
    let root = take_root(scenario);
    let (grant, owner_cap) = offer.accept(&mut pool, stake, &root, scenario.ctx());
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    let grant_id = object::id(&grant);
    grant.share();
    transfer::public_transfer(owner_cap, sender);
    grant_id
}

fun cancel_expired_at(scenario: &mut Scenario, offer_id: ID, ms: u64) {
    next_at(scenario, STRANGER, ms);
    take_offer(scenario, offer_id).cancel_expired();
}

fun assert_offer_settled(scenario: &mut Scenario, provider: u64, owner: u64) {
    scenario.next_tx(STRANGER);
    assert_eq!(test_scenario::settled_balance<CURRENCY>(PROVIDER), provider);
    assert_eq!(test_scenario::settled_balance<CURRENCY>(OWNER), owner);
}

// === New ===

#[test]
fun new_stores_fields_and_returns_the_provider_cap() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    let created = event::events_by_type<RoyaltyAdvanceOfferCreatedEvent<CURRENCY>>();
    assert_eq!(created.length(), 1);
    let (
        event_offer_id,
        event_pool_id,
        provider,
        owner,
        value,
        shares,
        recipient_share_bps,
        repayment_value,
        duration_ms,
        expires_at_ms,
    ) = royalty_advance::royalty_advance_offer_created_fields_for_testing(&created[0]);
    assert_eq!(event_offer_id, offer_id);
    assert_eq!(event_pool_id, pool_id);
    assert_eq!(provider, PROVIDER);
    assert_eq!(owner, OWNER);
    assert_eq!(value, PAYMENT);
    assert_eq!(shares, SHARES);
    assert_eq!(recipient_share_bps, HALF);
    assert_eq!(repayment_value, option::some(REPAYMENT_VALUE));
    assert_eq!(duration_ms, option::some(DURATION));
    assert_eq!(expires_at_ms, EXPIRES_AT);
    scenario.next_tx(PROVIDER);
    let offer = take_offer(&scenario, offer_id);
    assert_eq!(offer.pool_id(), pool_id);
    assert_eq!(offer.provider(), PROVIDER);
    assert_eq!(offer.owner(), OWNER);
    assert_eq!(offer.payment_value(), PAYMENT);
    assert_eq!(offer.shares(), SHARES);
    assert_eq!(offer.terms(), offer_terms());
    assert_eq!(offer.expires_at_ms(), EXPIRES_AT);
    let cap_address = offer.derive_provider_cap_address();
    test_scenario::return_shared(offer);
    let cap = provider_cap(&scenario, offer_id);
    assert_eq!(cap.offer_id(), offer_id);
    assert_eq!(object::id_address(&cap), cap_address);
    cap.destroy_provider_cap();
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_advance::EZeroPayment)]
fun new_rejects_zero_payment() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    scenario.next_tx(PROVIDER);
    let (_offer, _cap) = new_offer(&mut scenario, pool_id, 0, SHARES);
    abort
}

#[test, expected_failure(abort_code = royalty_advance::EZeroShares)]
fun new_rejects_zero_shares() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    scenario.next_tx(PROVIDER);
    let (_offer, _cap) = new_offer(&mut scenario, pool_id, PAYMENT, 0);
    abort
}

#[test, expected_failure(abort_code = royalty_advance::EExpired)]
fun new_rejects_expiry_at_now() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    next_at(&mut scenario, PROVIDER, EXPIRES_AT);
    let (_offer, _cap) = new_offer(&mut scenario, pool_id, PAYMENT, SHARES);
    abort
}

// === Accept ===

#[test]
fun accept_pays_the_owner_and_grants_an_active_stake() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    let grant_id = accept_with(&mut scenario, OWNER, offer_id, pool_id, SHARES, EXPIRES_AT - 1);
    let accepted = event::events_by_type<RoyaltyAdvanceOfferAcceptedEvent>();
    assert_eq!(accepted.length(), 1);
    let (
        event_offer_id,
        event_grant_id,
        event_provider,
        event_owner,
        event_value,
    ) = royalty_advance::royalty_advance_offer_accepted_fields_for_testing(&accepted[0]);
    assert_eq!(event_offer_id, offer_id);
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(event_provider, PROVIDER);
    assert_eq!(event_owner, OWNER);
    assert_eq!(event_value, PAYMENT);
    let created = event::events_by_type<RoyaltyGrantCreatedEvent<CURRENCY>>();
    assert_eq!(created.length(), 1);
    let (
        created_grant_id,
        _,
        created_pool_id,
        shares,
        owner,
        recipient,
        _,
        _,
        _,
    ) = royalty_grant::royalty_grant_created_fields_for_testing(&created[0]);
    assert_eq!(created_grant_id, grant_id);
    assert_eq!(created_pool_id, pool_id);
    assert_eq!(shares, SHARES);
    assert_eq!(owner, OWNER);
    assert_eq!(recipient, PROVIDER);
    let effects = scenario.next_tx(STRANGER);
    assert!(effects.deleted().contains(&offer_id));
    assert_offer_settled(&mut scenario, 0, PAYMENT);
    let grant = take_grant(&scenario, grant_id);
    assert_eq!(grant.stake().value(), SHARES);
    assert_eq!(grant.owner(), OWNER);
    assert_eq!(grant.recipient(), PROVIDER);
    assert_eq!(grant.recipient_share(), bps::new(HALF));
    assert_eq!(grant.repayment_value(), option::some(REPAYMENT_VALUE));
    assert!(grant.is_active());
    assert_eq!(grant.activated_at_ms(), option::some(EXPIRES_AT - 1));
    assert_eq!(grant.ends_at_ms(), option::some(EXPIRES_AT - 1 + DURATION));
    test_scenario::return_shared(grant);
    test_scenario::end(scenario);
}

#[test]
fun accept_registers_the_stake_in_the_currency_pool() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    let grant_id = accept_with(&mut scenario, OWNER, offer_id, pool_id, SHARES, NOW);
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert_eq!(grant.stake().pool_ids(), vector[pool_id]);
    test_scenario::return_shared(grant);
    let pool = take_pool<CURRENCY>(&scenario, pool_id);
    assert_eq!(pool.staked_shares(), SHARES);
    test_scenario::return_shared(pool);
    test_scenario::end(scenario);
}

#[test]
fun stranger_accepts_keeps_the_owner_cap_and_the_owner_is_paid() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    let grant_id = accept_with(&mut scenario, STRANGER, offer_id, pool_id, SHARES, NOW);
    assert_offer_settled(&mut scenario, 0, PAYMENT);
    assert_eq!(test_scenario::settled_balance<CURRENCY>(STRANGER), 0);
    assert!(!test_scenario::has_most_recent_for_address<RoyaltyGrantOwnerCap>(OWNER));
    assert!(!test_scenario::has_most_recent_for_address<RoyaltyGrantRecipientCap>(STRANGER));
    assert!(!test_scenario::has_most_recent_for_address<RoyaltyGrantRecipientCap>(OWNER));
    assert!(!test_scenario::has_most_recent_for_address<RoyaltyGrantOwnerCap>(PROVIDER));
    let cap = owner_cap(&scenario, STRANGER, grant_id);
    assert_eq!(cap.grant_id(), grant_id);
    test_scenario::return_to_address(STRANGER, cap);
    let grant = take_grant(&scenario, grant_id);
    assert!(grant.is_active());
    let cap = recipient_cap(&scenario, PROVIDER, grant_id);
    assert_eq!(cap.grant_id(), grant_id);
    assert_eq!(object::id_address(&cap), grant.derive_recipient_cap_address());
    test_scenario::return_shared(grant);
    royalty_grant::destroy_recipient_cap(cap);
    test_scenario::end(scenario);
}

#[test]
fun accepted_grant_sweeps_to_the_provider() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    let grant_id = accept_with(&mut scenario, OWNER, offer_id, pool_id, SHARES, NOW);
    deposit(&mut scenario, pool_id, 300);
    assert_eq!(sweep(&mut scenario, grant_id, pool_id), 300);
    assert_offer_settled(&mut scenario, 150, PAYMENT + 150);
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert_eq!(grant.repaid_value(), 150);
    test_scenario::return_shared(grant);
    test_scenario::end(scenario);
}

#[test]
fun accepted_grant_reclaim_at_term_end_pays_provider_final_royalties() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    let grant_id = accept_with(&mut scenario, OWNER, offer_id, pool_id, SHARES, NOW);
    deposit(&mut scenario, pool_id, 400);
    next_at(&mut scenario, OWNER, NOW + DURATION);
    let grant = take_grant(&scenario, grant_id);
    let cap = owner_cap(&scenario, OWNER, grant_id);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let root = take_root(&scenario);
    let stake = grant.reclaim(cap, &mut pool, &root);
    assert_eq!(pool.pending_royalties(&stake), 0);
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    destroy(stake);
    assert_offer_settled(&mut scenario, 200, PAYMENT + 200);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_advance::EWrongPool)]
fun accept_rejects_another_works_pool_and_stake() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    scenario.next_tx(OWNER);
    let mut other_parent = object::new(scenario.ctx());
    let (other_issuance, mut other_shares) = issuance::new(&mut other_parent, SUPPLY, 6);
    let mut other_pool = royalty_pool::new_for_testing<CURRENCY>(
        &mut other_parent,
        &other_issuance,
    );
    let other_stake = royalty_pool_stake::new(other_shares.split(SHARES), scenario.ctx());
    let offer = take_offer(&scenario, offer_id);
    let root = take_root(&scenario);
    let (_grant, _owner_cap) = offer.accept(&mut other_pool, other_stake, &root, scenario.ctx());
    abort
}

#[test, expected_failure(abort_code = royalty_pool::EWrongIssuance)]
fun accept_rejects_foreign_issuance_stake() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    scenario.next_tx(OWNER);
    let mut other_parent = object::new(scenario.ctx());
    let (_other_issuance, mut other_shares) = issuance::new(&mut other_parent, SUPPLY, 6);
    let foreign_stake = royalty_pool_stake::new(other_shares.split(SHARES), scenario.ctx());
    let offer = take_offer(&scenario, offer_id);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let root = take_root(&scenario);
    let (_grant, _owner_cap) = offer.accept(&mut pool, foreign_stake, &root, scenario.ctx());
    abort
}

#[test, expected_failure(abort_code = royalty_advance::EWrongShares)]
fun accept_rejects_wrong_shares() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    accept_with(&mut scenario, OWNER, offer_id, pool_id, SHARES + 1, NOW);
    abort
}

#[test, expected_failure(abort_code = royalty_advance::EExpired)]
fun accept_rejects_at_expiry() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    accept_with(&mut scenario, OWNER, offer_id, pool_id, SHARES, EXPIRES_AT);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EStakeRegistered)]
fun accept_rejects_a_registered_stake() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let other_pool_id = new_pool<OTHER_CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    scenario.next_tx(OWNER);
    let offer = take_offer(&scenario, offer_id);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let mut other_pool = take_pool<OTHER_CURRENCY>(&scenario, other_pool_id);
    let mut stake = new_stake(&mut scenario, SHARES);
    let root = take_root(&scenario);
    other_pool.register_stake(&mut stake, &root);
    let (_grant, _owner_cap) = offer.accept(&mut pool, stake, &root, scenario.ctx());
    abort
}

// === Cancel ===

#[test]
fun provider_cancels_with_the_cap() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    scenario.next_tx(PROVIDER);
    let cap = provider_cap(&scenario, offer_id);
    let cap_id = object::id(&cap);
    take_offer(&scenario, offer_id).cancel(cap);
    let cancelled = event::events_by_type<RoyaltyAdvanceOfferCancelledEvent>();
    assert_eq!(cancelled.length(), 1);
    let (
        event_offer_id,
        event_provider,
        event_value,
    ) = royalty_advance::royalty_advance_offer_cancelled_fields_for_testing(&cancelled[0]);
    assert_eq!(event_offer_id, offer_id);
    assert_eq!(event_provider, PROVIDER);
    assert_eq!(event_value, PAYMENT);
    let effects = scenario.next_tx(PROVIDER);
    assert!(effects.deleted().contains(&offer_id));
    assert!(effects.deleted().contains(&cap_id));
    assert_offer_settled(&mut scenario, PAYMENT, 0);
    test_scenario::end(scenario);
}

#[test]
fun anyone_cancels_at_expiry() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    cancel_expired_at(&mut scenario, offer_id, EXPIRES_AT);
    let cancelled = event::events_by_type<RoyaltyAdvanceOfferCancelledEvent>();
    assert_eq!(cancelled.length(), 1);
    let (
        event_offer_id,
        event_provider,
        event_value,
    ) = royalty_advance::royalty_advance_offer_cancelled_fields_for_testing(&cancelled[0]);
    assert_eq!(event_offer_id, offer_id);
    assert_eq!(event_provider, PROVIDER);
    assert_eq!(event_value, PAYMENT);
    let effects = scenario.next_tx(STRANGER);
    assert!(effects.deleted().contains(&offer_id));
    assert_offer_settled(&mut scenario, PAYMENT, 0);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_advance::ENotExpired)]
fun no_one_cancels_an_unexpired_offer_without_the_cap() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    cancel_expired_at(&mut scenario, offer_id, EXPIRES_AT - 1);
    abort
}

#[test, expected_failure(abort_code = derived_object::ESharedObjectRelease)]
fun shared_provider_cap_cannot_cancel() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    scenario.next_tx(PROVIDER);
    let (offer, cap) = new_offer(&mut scenario, pool_id, PAYMENT, SHARES);
    let offer_id = object::id(&offer);
    transfer::public_share_object(cap);
    offer.share();
    scenario.next_tx(PROVIDER);
    let cap = scenario.take_shared<RoyaltyAdvanceOfferProviderCap>();
    take_offer(&scenario, offer_id).cancel(cap);
    abort
}

#[test, expected_failure(abort_code = royalty_advance::EUnauthorized)]
fun another_offers_provider_cap_cannot_cancel() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let offer_id = offer(&mut scenario, pool_id);
    let other_offer_id = offer(&mut scenario, pool_id);
    scenario.next_tx(PROVIDER);
    let cap = provider_cap(&scenario, other_offer_id);
    take_offer(&scenario, offer_id).cancel(cap);
    abort
}
