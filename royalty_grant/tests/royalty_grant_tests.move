// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module royalty_grant::royalty_grant_tests;

use bps::bps;
use royalty_grant::royalty_grant::{
    Self,
    RoyaltyGrant,
    RoyaltyGrantOwnerCap,
    RoyaltyGrantRecipientCap,
    RoyaltyGrantTerms,
    RoyaltyGrantCreatedEvent,
    RoyaltyGrantActivatedEvent,
    RoyaltyGrantSweptEvent,
    RoyaltyGrantBoughtOutEvent,
    RoyaltyGrantCancelledEvent,
    RoyaltyGrantReclaimedEvent,
    RoyaltyGrantEndedEvent,
    RoyaltyGrantWaivedEvent,
    RoyaltyGrantOwnerSetEvent,
    RoyaltyGrantRecipientSetEvent,
};
use royalty_pool::{royalty_pool::{Self, RoyaltyPool}, royalty_pool_stake::{Self, RoyaltyPoolStake}};
use share::{issuance::{Self, Issuance}, share::Share};
use std::unit_test::{assert_eq, destroy};
use sui::{
    accumulator::{Self, AccumulatorRoot},
    balance::{Self, Balance},
    clock,
    derived_object,
    event,
    test_scenario::{Self, Scenario}
};

// === Test Types ===

const OWNER: address = @0xB1;
const RECIPIENT: address = @0xA1;
const NEW_OWNER: address = @0xB2;
const NEW_RECIPIENT: address = @0xA2;
const STRANGER: address = @0x51;

const NOW: u64 = 1_000;
const ACTIVATED_AT: u64 = 1_500;
const DURATION: u64 = 10_000;
const MAX_MS: u64 = 18_446_744_073_709_551_615;
const ENDS_AT: u64 = 11_000;
const SHARES: u64 = 100;
const ROYALTY_VALUE: u64 = 1_000;
const REPAYMENT_VALUE: u64 = 1_000;
const FULL: u16 = 10_000;
const HALF: u16 = 5_000;

const SUPPLY: u64 = 100_000_000_000_000;

public struct CURRENCY() has drop;

public struct ShareSupply has key {
    id: UID,
    shares: Share,
}
public struct OTHER_CURRENCY() has drop;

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

fun next_ms(): u64 {
    clock::borrow().timestamp_ms() + 1
}

fun take_grant(scenario: &Scenario, grant_id: ID): RoyaltyGrant<CURRENCY> {
    scenario.take_shared_by_id(grant_id)
}

fun take_pool<Currency>(scenario: &Scenario, pool_id: ID): RoyaltyPool<Currency> {
    scenario.take_shared_by_id(pool_id)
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

fun terms(
    recipient_share: u16,
    repayment_value: Option<u64>,
    duration_ms: Option<u64>,
): RoyaltyGrantTerms {
    royalty_grant::new_terms(bps::new(recipient_share), repayment_value, duration_ms)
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

fun new_pool<Currency>(scenario: &mut Scenario): ID {
    scenario.next_tx(STRANGER);
    let mut parent = object::new(scenario.ctx());
    let issuance = scenario.take_immutable<Issuance>();
    let pool = royalty_pool::new_for_testing<Currency>(&mut parent, &issuance);
    let pool_id = object::id(&pool);
    pool.share();
    test_scenario::return_immutable(issuance);
    destroy(parent);
    pool_id
}

fun register_outside_stake(scenario: &mut Scenario, pool_id: ID) {
    scenario.next_tx(STRANGER);
    let mut pool = take_pool<CURRENCY>(scenario, pool_id);
    let root = take_root(scenario);
    let mut stake = new_stake(scenario, SHARES);
    pool.register_stake(&mut stake, &root);
    transfer::public_transfer(stake, STRANGER);
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
}

fun grant_in(
    scenario: &mut Scenario,
    pool_id: ID,
    recipient_share: u16,
    repayment_value: Option<u64>,
    duration_ms: Option<u64>,
): ID {
    scenario.next_tx(OWNER);
    let mut pool = take_pool<CURRENCY>(scenario, pool_id);
    let stake = new_stake(scenario, SHARES);
    let root = take_root(scenario);
    let (grant, owner_cap) = royalty_grant::new(
        &mut pool,
        stake,
        OWNER,
        RECIPIENT,
        terms(recipient_share, repayment_value, duration_ms),
        &root,
        scenario.ctx(),
    );
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    let grant_id = object::id(&grant);
    transfer::public_transfer(owner_cap, OWNER);
    grant.share();
    grant_id
}

fun activate_in_tx(
    scenario: &mut Scenario,
    grant: &mut RoyaltyGrant<CURRENCY>,
    pool_id: ID,
): RoyaltyGrantRecipientCap {
    let mut pool = take_pool<CURRENCY>(scenario, pool_id);
    let root = take_root(scenario);
    let cap = grant.activate(&mut pool, &root, scenario.ctx());
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    cap
}

fun activate_at(scenario: &mut Scenario, sender: address, grant_id: ID, pool_id: ID, ms: u64) {
    next_at(scenario, sender, ms);
    let mut grant = take_grant(scenario, grant_id);
    let cap = activate_in_tx(scenario, &mut grant, pool_id);
    transfer::public_transfer(cap, sender);
    test_scenario::return_shared(grant);
}

fun activate(scenario: &mut Scenario, sender: address, grant_id: ID, pool_id: ID) {
    activate_at(scenario, sender, grant_id, pool_id, next_ms());
}

fun pending(
    scenario: &mut Scenario,
    recipient_share: u16,
    repayment_value: Option<u64>,
    duration_ms: Option<u64>,
): (ID, ID) {
    let pool_id = new_pool<CURRENCY>(scenario);
    let grant_id = grant_in(scenario, pool_id, recipient_share, repayment_value, duration_ms);
    (grant_id, pool_id)
}

fun granted(
    scenario: &mut Scenario,
    recipient_share: u16,
    repayment_value: Option<u64>,
    duration_ms: Option<u64>,
): (ID, ID) {
    let (grant_id, pool_id) = pending(scenario, recipient_share, repayment_value, duration_ms);
    activate(scenario, RECIPIENT, grant_id, pool_id);
    (grant_id, pool_id)
}

fun granted_at_now(
    scenario: &mut Scenario,
    recipient_share: u16,
    repayment_value: Option<u64>,
): (ID, ID) {
    let (grant_id, pool_id) = pending(
        scenario,
        recipient_share,
        repayment_value,
        option::some(DURATION),
    );
    activate_at(scenario, RECIPIENT, grant_id, pool_id, NOW);
    (grant_id, pool_id)
}

fun recoup(scenario: &mut Scenario): (ID, ID) {
    granted(scenario, FULL, option::some(REPAYMENT_VALUE), option::none())
}

fun term(scenario: &mut Scenario, recipient_share: u16): (ID, ID) {
    granted_at_now(scenario, recipient_share, option::none())
}

fun capped_term(scenario: &mut Scenario, recipient_share: u16): (ID, ID) {
    granted_at_now(scenario, recipient_share, option::some(REPAYMENT_VALUE))
}

fun deposit(scenario: &mut Scenario, pool_id: ID, value: u64) {
    scenario.next_tx(STRANGER);
    let mut pool = take_pool<CURRENCY>(scenario, pool_id);
    pool.deposit(payment(value));
    test_scenario::return_shared(pool);
}

fun pending_royalties(scenario: &mut Scenario, grant_id: ID, pool_id: ID): u64 {
    scenario.next_tx(STRANGER);
    let grant = take_grant(scenario, grant_id);
    let pool = take_pool<CURRENCY>(scenario, pool_id);
    let value = pool.pending_royalties(grant.stake());
    test_scenario::return_shared(pool);
    test_scenario::return_shared(grant);
    value
}

fun sweep_in_tx(scenario: &mut Scenario, grant: &mut RoyaltyGrant<CURRENCY>, pool_id: ID) {
    let mut pool = take_pool<CURRENCY>(scenario, pool_id);
    let root = take_root(scenario);
    let before = event::events_by_type<RoyaltyGrantSweptEvent<CURRENCY>>().length();
    let value = grant.sweep(&mut pool, &root);
    let events = event::events_by_type<RoyaltyGrantSweptEvent<CURRENCY>>();
    let expected = if (events.length() == before) 0
    else {
        let (
            _,
            _,
            recipient,
            recipient_value,
            owner,
            owner_value,
            _,
        ) = royalty_grant::royalty_grant_swept_fields_for_testing(
            &events[events.length() - 1],
        );
        assert_eq!(recipient, grant.recipient());
        assert_eq!(owner, grant.owner());
        recipient_value + owner_value
    };
    assert_eq!(value, expected);
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
}

fun sweep_at(
    scenario: &mut Scenario,
    grant_id: ID,
    pool_id: ID,
    ms: u64,
): vector<RoyaltyGrantSweptEvent<CURRENCY>> {
    next_at(scenario, STRANGER, ms);
    let mut grant = take_grant(scenario, grant_id);
    sweep_in_tx(scenario, &mut grant, pool_id);
    test_scenario::return_shared(grant);
    event::events_by_type<RoyaltyGrantSweptEvent<CURRENCY>>()
}

fun sweep(
    scenario: &mut Scenario,
    grant_id: ID,
    pool_id: ID,
): vector<RoyaltyGrantSweptEvent<CURRENCY>> {
    sweep_at(scenario, grant_id, pool_id, next_ms())
}

fun sweep_value(
    scenario: &mut Scenario,
    grant_id: ID,
    pool_id: ID,
    value: u64,
): vector<RoyaltyGrantSweptEvent<CURRENCY>> {
    deposit(scenario, pool_id, value);
    sweep(scenario, grant_id, pool_id)
}

fun buyout(scenario: &mut Scenario, grant_id: ID, value: u64) {
    scenario.next_tx(STRANGER);
    let mut grant = take_grant(scenario, grant_id);
    grant.buyout(payment(value));
    test_scenario::return_shared(grant);
}

fun cancel_with(scenario: &mut Scenario, grant_id: ID, cap_grant_id: ID) {
    scenario.next_tx(OWNER);
    let grant = take_grant(scenario, grant_id);
    let cap = owner_cap(scenario, OWNER, cap_grant_id);
    destroy(grant.cancel(cap));
}

fun waive_at(scenario: &mut Scenario, grant_id: ID, holder: address, cap_grant_id: ID, ms: u64) {
    next_at(scenario, holder, ms);
    let mut grant = take_grant(scenario, grant_id);
    let cap = recipient_cap(scenario, holder, cap_grant_id);
    grant.waive(&cap);
    test_scenario::return_to_address(holder, cap);
    test_scenario::return_shared(grant);
}

fun reclaim_at(scenario: &mut Scenario, grant_id: ID, pool_id: ID, holder: address, ms: u64) {
    next_at(scenario, holder, ms);
    let grant = take_grant(scenario, grant_id);
    let mut pool = take_pool<CURRENCY>(scenario, pool_id);
    let root = take_root(scenario);
    let stake_id = object::id(grant.stake());
    let cap = owner_cap(scenario, holder, grant_id);
    let cap_id = object::id(&cap);
    let stake = grant.reclaim(cap, &mut pool, &root);
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    assert_eq!(object::id(&stake), stake_id);
    assert_eq!(stake.value(), SHARES);
    assert!(stake.has_registration(pool_id));
    let reclaimed = event::events_by_type<RoyaltyGrantReclaimedEvent>();
    assert_eq!(reclaimed.length(), 1);
    let (
        event_grant_id,
        event_stake_id,
    ) = royalty_grant::royalty_grant_reclaimed_fields_for_testing(&reclaimed[0]);
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(event_stake_id, stake_id);
    destroy(stake);
    let effects = scenario.next_tx(STRANGER);
    assert!(effects.deleted().contains(&grant_id));
    assert!(effects.deleted().contains(&cap_id));
    assert_eq!(effects.deleted().length(), 3);
}

fun reclaim(scenario: &mut Scenario, grant_id: ID, pool_id: ID, holder: address) {
    reclaim_at(scenario, grant_id, pool_id, holder, next_ms());
}

fun assert_swept(
    event: &RoyaltyGrantSweptEvent<CURRENCY>,
    grant_id: ID,
    pool_id: ID,
    recipient_value: u64,
    owner_value: u64,
    repaid_value: u64,
) {
    let (
        event_grant_id,
        event_pool_id,
        _,
        event_recipient_value,
        _,
        event_owner_value,
        event_repaid_value,
    ) = royalty_grant::royalty_grant_swept_fields_for_testing(event);
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(event_pool_id, pool_id);
    assert_eq!(event_recipient_value, recipient_value);
    assert_eq!(event_owner_value, owner_value);
    assert_eq!(event_repaid_value, repaid_value);
}

fun assert_repaid(scenario: &mut Scenario, grant_id: ID, repaid_value: u64) {
    scenario.next_tx(STRANGER);
    let grant = take_grant(scenario, grant_id);
    assert_eq!(grant.repaid_value(), repaid_value);
    assert_eq!(grant.remaining_value(), option::some(REPAYMENT_VALUE - repaid_value));
    test_scenario::return_shared(grant);
}

fun assert_reclaimable_at(scenario: &mut Scenario, grant_id: ID, ms: u64, expected: bool) {
    next_at(scenario, STRANGER, ms);
    let grant = take_grant(scenario, grant_id);
    assert_eq!(grant.is_reclaimable(), expected);
    test_scenario::return_shared(grant);
}

fun assert_reclaimable(scenario: &mut Scenario, grant_id: ID, expected: bool) {
    assert_reclaimable_at(scenario, grant_id, next_ms(), expected);
}

fun assert_settled(scenario: &mut Scenario, recipient: u64, owner: u64) {
    scenario.next_tx(STRANGER);
    assert_eq!(test_scenario::settled_balance<CURRENCY>(RECIPIENT), recipient);
    assert_eq!(test_scenario::settled_balance<CURRENCY>(OWNER), owner);
}

// === Terms ===

#[test]
fun new_terms_stores_values() {
    let terms = terms(HALF, option::some(REPAYMENT_VALUE), option::some(DURATION));
    assert_eq!(terms.recipient_share(), bps::new(HALF));
    assert_eq!(terms.repayment_value(), option::some(REPAYMENT_VALUE));
    assert_eq!(terms.duration_ms(), option::some(DURATION));
}

#[test, expected_failure(abort_code = royalty_grant::EZeroRecipientShare)]
fun new_terms_rejects_zero_recipient_share() {
    terms(0, option::some(REPAYMENT_VALUE), option::none());
}

#[test, expected_failure(abort_code = royalty_grant::EZeroRepaymentValue)]
fun new_terms_rejects_zero_repayment_value() {
    terms(FULL, option::some(0), option::none());
}

#[test, expected_failure(abort_code = royalty_grant::EZeroDuration)]
fun new_terms_rejects_zero_duration() {
    terms(FULL, option::none(), option::some(0));
}

#[test, expected_failure(abort_code = royalty_grant::ENoTerms)]
fun new_terms_rejects_no_repayment_value_and_no_duration() {
    terms(FULL, option::none(), option::none());
}

// === New ===

#[test]
fun new_registers_stake_stores_fields_and_returns_owner_cap() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    scenario.next_tx(OWNER);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let stake = new_stake(&mut scenario, SHARES);
    let stake_id = object::id(&stake);
    let root = take_root(&scenario);
    let (grant, owner_cap) = royalty_grant::new(
        &mut pool,
        stake,
        OWNER,
        RECIPIENT,
        terms(HALF, option::some(REPAYMENT_VALUE), option::some(DURATION)),
        &root,
        scenario.ctx(),
    );
    test_scenario::return_shared(root);
    assert_eq!(pool.staked_shares(), SHARES);
    test_scenario::return_shared(pool);
    let grant_id = object::id(&grant);
    assert_eq!(owner_cap.grant_id(), grant_id);
    assert_eq!(object::id_address(&owner_cap), grant.derive_owner_cap_address());
    assert_eq!(
        object::id_address(&owner_cap),
        royalty_grant::derive_owner_cap_address_for_testing(grant_id),
    );
    assert_eq!(
        grant.derive_recipient_cap_address(),
        royalty_grant::derive_recipient_cap_address_for_testing(grant_id),
    );
    transfer::public_transfer(owner_cap, OWNER);
    grant.share();
    let created = event::events_by_type<RoyaltyGrantCreatedEvent<CURRENCY>>();
    assert_eq!(created.length(), 1);
    let (
        event_grant_id,
        event_stake_id,
        event_pool_id,
        shares,
        owner,
        recipient,
        recipient_share_bps,
        repayment_value,
        duration_ms,
    ) = royalty_grant::royalty_grant_created_fields_for_testing(&created[0]);
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(event_stake_id, stake_id);
    assert_eq!(event_pool_id, pool_id);
    assert_eq!(shares, SHARES);
    assert_eq!(owner, OWNER);
    assert_eq!(recipient, RECIPIENT);
    assert_eq!(recipient_share_bps, HALF);
    assert_eq!(repayment_value, option::some(REPAYMENT_VALUE));
    assert_eq!(duration_ms, option::some(DURATION));
    assert_eq!(event::events_by_type<RoyaltyGrantActivatedEvent>().length(), 0);
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert_eq!(object::id(grant.stake()), stake_id);
    assert_eq!(grant.stake().value(), SHARES);
    assert!(grant.stake().has_registration(pool_id));
    assert_eq!(grant.stake().pool_ids(), vector[pool_id]);
    assert_eq!(grant.owner(), OWNER);
    assert_eq!(grant.recipient(), RECIPIENT);
    assert_eq!(grant.recipient_share(), bps::new(HALF));
    assert_eq!(grant.repayment_value(), option::some(REPAYMENT_VALUE));
    assert_eq!(grant.repaid_value(), 0);
    assert_eq!(grant.remaining_value(), option::some(REPAYMENT_VALUE));
    assert_eq!(grant.duration_ms(), option::some(DURATION));
    test_scenario::return_shared(grant);
    let cap = owner_cap(&scenario, OWNER, grant_id);
    assert_eq!(cap.grant_id(), grant_id);
    test_scenario::return_to_address(OWNER, cap);
    test_scenario::end(scenario);
}

#[test]
fun new_creates_a_pending_grant_without_a_recipient_cap() {
    let mut scenario = begin();
    let (grant_id, _) = pending(
        &mut scenario,
        FULL,
        option::some(REPAYMENT_VALUE),
        option::some(DURATION),
    );
    next_at(&mut scenario, STRANGER, MAX_MS);
    let grant = take_grant(&scenario, grant_id);
    assert!(grant.is_pending());
    assert!(!grant.is_active());
    assert!(!grant.is_ended());
    assert_eq!(grant.activated_at_ms(), option::none());
    assert_eq!(grant.ends_at_ms(), option::none());
    assert_eq!(grant.ended_at_ms(), option::none());
    assert!(!grant.is_reclaimable());
    test_scenario::return_shared(grant);
    assert!(!test_scenario::has_most_recent_for_address<RoyaltyGrantRecipientCap>(RECIPIENT));
    assert!(!test_scenario::has_most_recent_for_address<RoyaltyGrantRecipientCap>(OWNER));
    test_scenario::end(scenario);
}

#[test]
fun new_without_repayment_value_or_duration_leaves_them_unset() {
    let mut scenario = begin();
    let (recoup_id, _) = recoup(&mut scenario);
    let (term_id, _) = term(&mut scenario, FULL);
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, recoup_id);
    assert_eq!(grant.ends_at_ms(), option::none());
    test_scenario::return_shared(grant);
    let grant = take_grant(&scenario, term_id);
    assert_eq!(grant.repayment_value(), option::none());
    assert_eq!(grant.remaining_value(), option::none());
    test_scenario::return_shared(grant);
    test_scenario::end(scenario);
}

#[test]
fun new_excludes_royalties_deposited_before_the_grant() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    register_outside_stake(&mut scenario, pool_id);
    deposit(&mut scenario, pool_id, ROYALTY_VALUE);
    let grant_id = grant_in(
        &mut scenario,
        pool_id,
        FULL,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    assert_eq!(pending_royalties(&mut scenario, grant_id, pool_id), 0);
    deposit(&mut scenario, pool_id, ROYALTY_VALUE);
    assert_eq!(pending_royalties(&mut scenario, grant_id, pool_id), ROYALTY_VALUE / 2);
    test_scenario::end(scenario);
}

#[test]
fun unregister_then_grant_keeps_pre_grant_royalties_with_owner() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    scenario.next_tx(OWNER);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let mut stake = new_stake(&mut scenario, SHARES);
    let root = take_root(&scenario);
    pool.register_stake(&mut stake, &root);
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    transfer::public_transfer(stake, OWNER);
    deposit(&mut scenario, pool_id, 400);
    scenario.next_tx(OWNER);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let mut stake = scenario.take_from_sender<RoyaltyPoolStake>();
    let root = take_root(&scenario);
    pool.unregister_stake(&mut stake, &root).send_funds(OWNER);
    let (grant, owner_cap) = royalty_grant::new(
        &mut pool,
        stake,
        OWNER,
        RECIPIENT,
        terms(HALF, option::some(REPAYMENT_VALUE), option::some(DURATION)),
        &root,
        scenario.ctx(),
    );
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    let grant_id = object::id(&grant);
    transfer::public_transfer(owner_cap, OWNER);
    grant.share();
    activate(&mut scenario, RECIPIENT, grant_id, pool_id);
    assert_settled(&mut scenario, 0, 400);
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 300);
    assert_swept(&swept[0], grant_id, pool_id, 150, 150, 150);
    assert_settled(&mut scenario, 150, 550);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_grant::EStakeRegistered)]
fun new_rejects_a_registered_stake() {
    let mut scenario = begin();
    let other_pool_id = new_pool<OTHER_CURRENCY>(&mut scenario);
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    scenario.next_tx(OWNER);
    let mut other_pool = take_pool<OTHER_CURRENCY>(&scenario, other_pool_id);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let mut stake = new_stake(&mut scenario, SHARES);
    let root = take_root(&scenario);
    other_pool.register_stake(&mut stake, &root);
    let (_grant, _owner_cap) = royalty_grant::new(
        &mut pool,
        stake,
        OWNER,
        RECIPIENT,
        terms(FULL, option::some(REPAYMENT_VALUE), option::none()),
        &root,
        scenario.ctx(),
    );
    abort
}

// === Activate ===

#[test]
fun activate_returns_the_recipient_cap_and_starts_the_term() {
    let mut scenario = begin();
    let (grant_id, pool_id) = pending(&mut scenario, FULL, option::none(), option::some(DURATION));
    next_at(&mut scenario, RECIPIENT, ACTIVATED_AT);
    let mut grant = take_grant(&scenario, grant_id);
    let cap = activate_in_tx(&mut scenario, &mut grant, pool_id);
    assert_eq!(cap.grant_id(), grant_id);
    assert_eq!(object::id_address(&cap), grant.derive_recipient_cap_address());
    assert!(!grant.is_pending());
    assert!(grant.is_active());
    assert!(!grant.is_ended());
    assert_eq!(grant.activated_at_ms(), option::some(ACTIVATED_AT));
    assert_eq!(grant.ends_at_ms(), option::some(ACTIVATED_AT + DURATION));
    assert_eq!(grant.ended_at_ms(), option::none());
    test_scenario::return_shared(grant);
    royalty_grant::destroy_recipient_cap(cap);
    let activated = event::events_by_type<RoyaltyGrantActivatedEvent>();
    assert_eq!(activated.length(), 1);
    let (
        event_grant_id,
        recipient,
        activated_at_ms,
        ends_at_ms,
    ) = royalty_grant::royalty_grant_activated_fields_for_testing(&activated[0]);
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(recipient, RECIPIENT);
    assert_eq!(activated_at_ms, ACTIVATED_AT);
    assert_eq!(ends_at_ms, option::some(ACTIVATED_AT + DURATION));
    test_scenario::end(scenario);
}

#[test]
fun activate_saturates_a_term_past_the_end_of_time() {
    let mut scenario = begin();
    let (grant_id, _) = granted(&mut scenario, FULL, option::none(), option::some(MAX_MS));
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert_eq!(grant.ends_at_ms(), option::some(MAX_MS));
    test_scenario::return_shared(grant);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_grant::ENotRecipient)]
fun activate_rejects_anyone_but_the_recipient() {
    let mut scenario = begin();
    let (grant_id, pool_id) = pending(
        &mut scenario,
        FULL,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    activate(&mut scenario, OWNER, grant_id, pool_id);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::ENotPending)]
fun activate_twice_aborts() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    activate(&mut scenario, RECIPIENT, grant_id, pool_id);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EPendingRoyalties)]
fun activate_rejects_unswept_royalties() {
    let mut scenario = begin();
    let (grant_id, pool_id) = pending(
        &mut scenario,
        FULL,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    deposit(&mut scenario, pool_id, ROYALTY_VALUE);
    activate(&mut scenario, RECIPIENT, grant_id, pool_id);
    abort
}

#[test]
fun sweep_then_activate_in_one_tx_keeps_prior_royalties_with_the_owner() {
    let mut scenario = begin();
    let (grant_id, pool_id) = pending(
        &mut scenario,
        FULL,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    deposit(&mut scenario, pool_id, 300);
    scenario.next_tx(RECIPIENT);
    let mut grant = take_grant(&scenario, grant_id);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let root = take_root(&scenario);
    assert_eq!(grant.sweep(&mut pool, &root), 300);
    let cap = grant.activate(&mut pool, &root, scenario.ctx());
    assert!(grant.is_active());
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(grant);
    transfer::public_transfer(cap, RECIPIENT);
    assert_repaid(&mut scenario, grant_id, 0);
    assert_settled(&mut scenario, 0, 300);
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 200);
    assert_swept(&swept[0], grant_id, pool_id, 200, 0, 200);
    assert_settled(&mut scenario, 200, 300);
    test_scenario::end(scenario);
}

#[test]
fun new_active_returns_an_active_grant_and_the_recipient_cap() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    next_at(&mut scenario, OWNER, NOW);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let stake = new_stake(&mut scenario, SHARES);
    let root = take_root(&scenario);
    let (grant, owner_cap, recipient_cap) = royalty_grant::new_active(
        &mut pool,
        stake,
        OWNER,
        RECIPIENT,
        terms(FULL, option::none(), option::some(DURATION)),
        &root,
        scenario.ctx(),
    );
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    let grant_id = object::id(&grant);
    assert!(grant.is_active());
    assert_eq!(grant.activated_at_ms(), option::some(NOW));
    assert_eq!(grant.ends_at_ms(), option::some(ENDS_AT));
    assert_eq!(owner_cap.grant_id(), grant_id);
    assert_eq!(recipient_cap.grant_id(), grant_id);
    assert_eq!(object::id_address(&recipient_cap), grant.derive_recipient_cap_address());
    assert_eq!(event::events_by_type<RoyaltyGrantCreatedEvent<CURRENCY>>().length(), 1);
    assert_eq!(event::events_by_type<RoyaltyGrantActivatedEvent>().length(), 1);
    transfer::public_transfer(owner_cap, OWNER);
    royalty_grant::destroy_recipient_cap(recipient_cap);
    grant.share();
    test_scenario::end(scenario);
}

// === Share ===

#[test]
fun share_makes_the_grant_a_shared_object() {
    let mut scenario = begin();
    let (grant_id, _) = recoup(&mut scenario);
    scenario.next_tx(OWNER);
    assert!(test_scenario::has_most_recent_shared<RoyaltyGrant<CURRENCY>>());
    let grant = take_grant(&scenario, grant_id);
    let owner_cap = owner_cap(&scenario, OWNER, grant_id);
    assert_eq!(object::id_address(&owner_cap), grant.derive_owner_cap_address());
    assert_eq!(owner_cap.grant_id(), grant_id);
    scenario.return_to_sender(owner_cap);
    test_scenario::return_shared(grant);
    test_scenario::end(scenario);
}

// === Sweep ===

#[test]
fun full_share_sweeps_accumulate_toward_repayment_value() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 300);
    assert_eq!(swept.length(), 1);
    assert_swept(&swept[0], grant_id, pool_id, 300, 0, 300);
    assert_repaid(&mut scenario, grant_id, 300);
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 400);
    assert_swept(&swept[0], grant_id, pool_id, 400, 0, 700);
    assert_repaid(&mut scenario, grant_id, 700);
    assert_settled(&mut scenario, 700, 0);
    test_scenario::end(scenario);
}

#[test]
fun final_sweep_splits_at_repayment_value() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    sweep_value(&mut scenario, grant_id, pool_id, 950);
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 120);
    assert_swept(&swept[0], grant_id, pool_id, 50, 70, REPAYMENT_VALUE);
    assert_repaid(&mut scenario, grant_id, REPAYMENT_VALUE);
    assert_settled(&mut scenario, REPAYMENT_VALUE, 70);
    test_scenario::end(scenario);
}

#[test]
fun sweeps_after_repayment_value_go_to_owner() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    sweep_value(&mut scenario, grant_id, pool_id, REPAYMENT_VALUE);
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 200);
    assert_swept(&swept[0], grant_id, pool_id, 0, 200, REPAYMENT_VALUE);
    assert_settled(&mut scenario, REPAYMENT_VALUE, 200);
    test_scenario::end(scenario);
}

#[test]
fun partial_share_splits_each_sweep_toward_repayment_value() {
    let mut scenario = begin();
    let (grant_id, pool_id) = granted(
        &mut scenario,
        HALF,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 1_800);
    assert_swept(&swept[0], grant_id, pool_id, 900, 900, 900);
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 400);
    assert_swept(&swept[0], grant_id, pool_id, 100, 300, REPAYMENT_VALUE);
    assert_settled(&mut scenario, REPAYMENT_VALUE, 1_200);
    test_scenario::end(scenario);
}

#[test]
fun partial_share_rounds_down_for_recipient() {
    let mut scenario = begin();
    let (grant_id, pool_id) = granted(
        &mut scenario,
        3_333,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 100);
    assert_swept(&swept[0], grant_id, pool_id, 33, 67, 33);
    assert_settled(&mut scenario, 33, 67);
    test_scenario::end(scenario);
}

#[test]
fun partial_share_carries_the_remainder_to_the_next_sweep() {
    let mut scenario = begin();
    let (grant_id, pool_id) = granted(
        &mut scenario,
        3_333,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 100);
    assert_swept(&swept[0], grant_id, pool_id, 33, 67, 33);
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 200);
    assert_swept(&swept[0], grant_id, pool_id, 66, 134, 99);
    assert_settled(&mut scenario, 99, 201);
    test_scenario::end(scenario);
}

#[test]
fun dust_sweeps_pay_the_recipient_their_share() {
    let mut scenario = begin();
    let (grant_id, pool_id) = granted(
        &mut scenario,
        HALF,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    10u64.do!(|i| {
        let swept = sweep_value(&mut scenario, grant_id, pool_id, 1);
        assert_swept(&swept[0], grant_id, pool_id, i % 2, 1 - i % 2, (i + 1) / 2);
    });
    assert_repaid(&mut scenario, grant_id, 5);
    assert_settled(&mut scenario, 5, 5);
    test_scenario::end(scenario);
}

#[test]
fun term_takes_recipient_share_without_repaying() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, HALF);
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 300);
    assert_swept(&swept[0], grant_id, pool_id, 150, 150, 0);
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert_eq!(grant.repaid_value(), 0);
    assert_eq!(grant.remaining_value(), option::none());
    test_scenario::return_shared(grant);
    assert_settled(&mut scenario, 150, 150);
    test_scenario::end(scenario);
}

#[test]
fun term_carries_the_remainder_so_sweeps_sum_to_the_share_of_the_total() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, 3_333);
    let mut recipient_total = 0;
    10u64.do!(|i| {
        let swept = sweep_value(&mut scenario, grant_id, pool_id, 7);
        let (
            _,
            _,
            _,
            recipient_value,
            _,
            owner_value,
            repaid_value,
        ) = royalty_grant::royalty_grant_swept_fields_for_testing(&swept[0]);
        assert_eq!(recipient_value + owner_value, 7);
        assert_eq!(repaid_value, 0);
        recipient_total = recipient_total + recipient_value;
        assert_eq!(recipient_total, (i + 1) * 7 * 3_333 / 10_000);
    });
    assert_settled(&mut scenario, 23, 47);
    test_scenario::end(scenario);
}

#[test]
fun term_sweep_before_end_pays_recipient() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, FULL);
    deposit(&mut scenario, pool_id, 300);
    let swept = sweep_at(&mut scenario, grant_id, pool_id, ENDS_AT - 1);
    assert_swept(&swept[0], grant_id, pool_id, 300, 0, 0);
    assert_settled(&mut scenario, 300, 0);
    test_scenario::end(scenario);
}

#[test]
fun term_final_sweep_at_end_pays_recipient_and_ends_grant() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, FULL);
    deposit(&mut scenario, pool_id, 300);
    let swept = sweep_at(&mut scenario, grant_id, pool_id, ENDS_AT);
    assert_swept(&swept[0], grant_id, pool_id, 300, 0, 0);
    let ended = event::events_by_type<RoyaltyGrantEndedEvent>();
    assert_eq!(ended.length(), 1);
    let (event_grant_id, ended_at_ms) = royalty_grant::royalty_grant_ended_fields_for_testing(
        &ended[0],
    );
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(ended_at_ms, ENDS_AT);
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert!(grant.is_ended());
    assert!(!grant.is_active());
    assert!(!grant.is_pending());
    assert_eq!(grant.ended_at_ms(), option::some(ENDS_AT));
    assert_eq!(grant.activated_at_ms(), option::none());
    assert_eq!(grant.ends_at_ms(), option::none());
    assert!(grant.is_reclaimable());
    test_scenario::return_shared(grant);
    assert_settled(&mut scenario, 300, 0);
    test_scenario::end(scenario);
}

#[test]
fun term_sweep_after_final_sweep_pays_owner() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, FULL);
    deposit(&mut scenario, pool_id, 300);
    let swept = sweep_at(&mut scenario, grant_id, pool_id, ENDS_AT);
    assert_swept(&swept[0], grant_id, pool_id, 300, 0, 0);
    deposit(&mut scenario, pool_id, 200);
    let swept = sweep_at(&mut scenario, grant_id, pool_id, ENDS_AT + 100);
    assert_swept(&swept[0], grant_id, pool_id, 0, 200, 0);
    assert_eq!(event::events_by_type<RoyaltyGrantEndedEvent>().length(), 0);
    assert_settled(&mut scenario, 300, 200);
    test_scenario::end(scenario);
}

#[test]
fun term_zero_sweep_at_end_transitions_to_ended() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, FULL);
    let swept = sweep_at(&mut scenario, grant_id, pool_id, ENDS_AT);
    assert_eq!(swept.length(), 0);
    let ended = event::events_by_type<RoyaltyGrantEndedEvent>();
    assert_eq!(ended.length(), 1);
    let (event_grant_id, ended_at_ms) = royalty_grant::royalty_grant_ended_fields_for_testing(
        &ended[0],
    );
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(ended_at_ms, ENDS_AT);
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert!(grant.is_ended());
    assert_eq!(grant.ended_at_ms(), option::some(ENDS_AT));
    test_scenario::return_shared(grant);
    // Repeat zero sweep while already Ended is silent
    let swept = sweep(&mut scenario, grant_id, pool_id);
    assert_eq!(swept.length(), 0);
    assert_eq!(event::num_events(), 0);
    // Post-expiry deposits now go 100% to owner
    deposit(&mut scenario, pool_id, 250);
    let swept = sweep(&mut scenario, grant_id, pool_id);
    assert_swept(&swept[0], grant_id, pool_id, 0, 250, 0);
    assert_settled(&mut scenario, 0, 250);
    test_scenario::end(scenario);
}

#[test]
fun capped_term_final_sweep_at_end_pays_recipient_then_later_sweeps_pay_owner() {
    let mut scenario = begin();
    let (grant_id, pool_id) = capped_term(&mut scenario, FULL);
    sweep_value(&mut scenario, grant_id, pool_id, 300);
    deposit(&mut scenario, pool_id, 200);
    let swept = sweep_at(&mut scenario, grant_id, pool_id, ENDS_AT);
    assert_swept(&swept[0], grant_id, pool_id, 200, 0, 500);
    assert_eq!(event::events_by_type<RoyaltyGrantEndedEvent>().length(), 1);
    assert_repaid(&mut scenario, grant_id, 500);
    deposit(&mut scenario, pool_id, 150);
    let swept = sweep(&mut scenario, grant_id, pool_id);
    assert_swept(&swept[0], grant_id, pool_id, 0, 150, 500);
    assert_repaid(&mut scenario, grant_id, 500);
    assert_settled(&mut scenario, 500, 150);
    test_scenario::end(scenario);
}

#[test]
fun sweep_while_pending_pays_the_owner() {
    let mut scenario = begin();
    let (grant_id, pool_id) = pending(
        &mut scenario,
        FULL,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 300);
    assert_swept(&swept[0], grant_id, pool_id, 0, 300, 0);
    assert_repaid(&mut scenario, grant_id, 0);
    assert_settled(&mut scenario, 0, 300);
    test_scenario::end(scenario);
}

#[test]
fun sweep_with_nothing_pending_returns_zero() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    let swept = sweep(&mut scenario, grant_id, pool_id);
    assert_eq!(swept.length(), 0);
    assert_eq!(event::num_events(), 0);
    test_scenario::end(scenario);
}

// === Buyout ===

#[test]
fun buyout_pays_recipient_the_remainder_and_makes_the_grant_reclaimable() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    sweep_value(&mut scenario, grant_id, pool_id, 300);
    next_at(&mut scenario, STRANGER, NOW);
    let mut grant = take_grant(&scenario, grant_id);
    grant.buyout(payment(700));
    assert!(grant.is_ended());
    assert!(!grant.is_active());
    assert_eq!(grant.ended_at_ms(), option::some(NOW));
    assert_eq!(grant.activated_at_ms(), option::none());
    assert_eq!(grant.ends_at_ms(), option::none());
    test_scenario::return_shared(grant);
    let bought_out = event::events_by_type<RoyaltyGrantBoughtOutEvent>();
    assert_eq!(bought_out.length(), 1);
    let (
        event_grant_id,
        event_recipient,
        value,
    ) = royalty_grant::royalty_grant_bought_out_fields_for_testing(&bought_out[0]);
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(event_recipient, RECIPIENT);
    assert_eq!(value, 700);
    let ended = event::events_by_type<RoyaltyGrantEndedEvent>();
    assert_eq!(ended.length(), 1);
    let (ended_grant_id, ended_at_ms) = royalty_grant::royalty_grant_ended_fields_for_testing(
        &ended[0],
    );
    assert_eq!(ended_grant_id, grant_id);
    assert_eq!(ended_at_ms, NOW);
    assert_repaid(&mut scenario, grant_id, REPAYMENT_VALUE);
    assert_reclaimable(&mut scenario, grant_id, true);
    // Sweeps after buyout pay 100% to owner
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 250);
    assert_swept(&swept[0], grant_id, pool_id, 0, 250, REPAYMENT_VALUE);
    assert_settled(&mut scenario, REPAYMENT_VALUE, 250);
    reclaim(&mut scenario, grant_id, pool_id, OWNER);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_grant::ENotActive)]
fun buyout_rejects_a_pending_grant() {
    let mut scenario = begin();
    let (grant_id, _) = pending(&mut scenario, FULL, option::some(REPAYMENT_VALUE), option::none());
    buyout(&mut scenario, grant_id, REPAYMENT_VALUE);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EAlreadyReclaimable)]
fun buyout_rejects_a_reclaimable_grant() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    sweep_value(&mut scenario, grant_id, pool_id, REPAYMENT_VALUE);
    buyout(&mut scenario, grant_id, 0);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EAlreadyReclaimable)]
fun buyout_rejects_a_grant_after_term_end() {
    let mut scenario = begin();
    let (grant_id, _) = granted(
        &mut scenario,
        FULL,
        option::some(REPAYMENT_VALUE),
        option::some(DURATION),
    );
    next_at(&mut scenario, STRANGER, NOW + DURATION);
    let mut grant = take_grant(&scenario, grant_id);
    grant.buyout(payment(REPAYMENT_VALUE));
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EWrongBuyout)]
fun buyout_rejects_too_little() {
    let mut scenario = begin();
    let (grant_id, _) = recoup(&mut scenario);
    buyout(&mut scenario, grant_id, REPAYMENT_VALUE - 1);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EWrongBuyout)]
fun buyout_rejects_too_much() {
    let mut scenario = begin();
    let (grant_id, _) = recoup(&mut scenario);
    buyout(&mut scenario, grant_id, REPAYMENT_VALUE + 1);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::ENoRepaymentValue)]
fun buyout_rejects_a_grant_without_repayment_value() {
    let mut scenario = begin();
    let (grant_id, _) = term(&mut scenario, FULL);
    buyout(&mut scenario, grant_id, REPAYMENT_VALUE);
    abort
}

// === Waive ===

#[test]
fun recipient_waives_a_repayment_only_grant() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    sweep_value(&mut scenario, grant_id, pool_id, 300);
    assert_reclaimable(&mut scenario, grant_id, false);
    // Deposit before waive: recipient explicitly waives remaining claims
    deposit(&mut scenario, pool_id, 100);
    waive_at(&mut scenario, grant_id, RECIPIENT, grant_id, NOW);
    let waived = event::events_by_type<RoyaltyGrantWaivedEvent>();
    assert_eq!(waived.length(), 1);
    let (event_grant_id, ended_at_ms) = royalty_grant::royalty_grant_waived_fields_for_testing(
        &waived[0],
    );
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(ended_at_ms, NOW);
    let ended = event::events_by_type<RoyaltyGrantEndedEvent>();
    assert_eq!(ended.length(), 1);
    let (ended_grant_id, event_ended_at_ms) = royalty_grant::royalty_grant_ended_fields_for_testing(
        &ended[0],
    );
    assert_eq!(ended_grant_id, grant_id);
    assert_eq!(event_ended_at_ms, NOW);
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert!(grant.is_ended());
    assert!(!grant.is_active());
    assert_eq!(grant.ended_at_ms(), option::some(NOW));
    assert_eq!(grant.ends_at_ms(), option::none());
    assert_eq!(grant.activated_at_ms(), option::none());
    test_scenario::return_shared(grant);
    let swept = sweep_value(&mut scenario, grant_id, pool_id, 200);
    assert_swept(&swept[0], grant_id, pool_id, 0, 300, 300);
    assert_reclaimable(&mut scenario, grant_id, true);
    reclaim(&mut scenario, grant_id, pool_id, OWNER);
    assert_settled(&mut scenario, 300, 300);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_grant::EUnauthorized)]
fun another_grants_recipient_cap_cannot_waive() {
    let mut scenario = begin();
    let (grant_id, _) = recoup(&mut scenario);
    let (other_grant_id, _) = recoup(&mut scenario);
    waive_at(&mut scenario, grant_id, RECIPIENT, other_grant_id, NOW);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EAlreadyReclaimable)]
fun waive_after_the_term_ended_aborts() {
    let mut scenario = begin();
    let (grant_id, _) = term(&mut scenario, FULL);
    waive_at(&mut scenario, grant_id, RECIPIENT, grant_id, NOW + DURATION);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EAlreadyReclaimable)]
fun waive_twice_aborts() {
    let mut scenario = begin();
    let (grant_id, _) = recoup(&mut scenario);
    waive_at(&mut scenario, grant_id, RECIPIENT, grant_id, NOW);
    waive_at(&mut scenario, grant_id, RECIPIENT, grant_id, NOW + 1);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EAlreadyReclaimable)]
fun waive_after_repayment_aborts() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    sweep_value(&mut scenario, grant_id, pool_id, REPAYMENT_VALUE);
    waive_at(&mut scenario, grant_id, RECIPIENT, grant_id, NOW);
    abort
}

#[test]
fun a_transferred_recipient_cap_moves_the_role() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    scenario.next_tx(RECIPIENT);
    transfer::public_transfer(recipient_cap(&scenario, RECIPIENT, grant_id), NEW_RECIPIENT);
    waive_at(&mut scenario, grant_id, NEW_RECIPIENT, grant_id, NOW);
    reclaim(&mut scenario, grant_id, pool_id, OWNER);
    test_scenario::end(scenario);
}

// === Cancel ===

#[test]
fun cancel_returns_the_stake_and_deletes_the_pending_grant() {
    let mut scenario = begin();
    let (grant_id, pool_id) = pending(
        &mut scenario,
        FULL,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    scenario.next_tx(OWNER);
    let grant = take_grant(&scenario, grant_id);
    let stake_id = object::id(grant.stake());
    let cap = owner_cap(&scenario, OWNER, grant_id);
    let cap_id = object::id(&cap);
    let stake = grant.cancel(cap);
    assert_eq!(object::id(&stake), stake_id);
    assert_eq!(stake.value(), SHARES);
    assert_eq!(stake.pool_ids(), vector[pool_id]);
    let cancelled = event::events_by_type<RoyaltyGrantCancelledEvent>();
    assert_eq!(cancelled.length(), 1);
    let (
        event_grant_id,
        event_stake_id,
    ) = royalty_grant::royalty_grant_cancelled_fields_for_testing(&cancelled[0]);
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(event_stake_id, stake_id);
    destroy(stake);
    let effects = scenario.next_tx(STRANGER);
    assert!(effects.deleted().contains(&grant_id));
    assert!(effects.deleted().contains(&cap_id));
    assert_eq!(effects.deleted().length(), 3);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_grant::EUnauthorized)]
fun cancel_rejects_the_owner_cap_of_another_grant() {
    let mut scenario = begin();
    let (grant_id, _) = pending(&mut scenario, FULL, option::some(REPAYMENT_VALUE), option::none());
    let (other_grant_id, _) = pending(
        &mut scenario,
        FULL,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    cancel_with(&mut scenario, grant_id, other_grant_id);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::ENotPending)]
fun cancel_rejects_an_active_grant() {
    let mut scenario = begin();
    let (grant_id, _) = recoup(&mut scenario);
    cancel_with(&mut scenario, grant_id, grant_id);
    abort
}

#[test, expected_failure(abort_code = derived_object::ESharedObjectRelease)]
fun cancel_rejects_a_shared_owner_cap() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    scenario.next_tx(OWNER);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let stake = new_stake(&mut scenario, SHARES);
    let root = take_root(&scenario);
    let (grant, owner_cap) = royalty_grant::new(
        &mut pool,
        stake,
        OWNER,
        RECIPIENT,
        terms(FULL, option::some(REPAYMENT_VALUE), option::none()),
        &root,
        scenario.ctx(),
    );
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    let grant_id = object::id(&grant);
    transfer::public_share_object(owner_cap);
    grant.share();
    scenario.next_tx(OWNER);
    let grant = take_grant(&scenario, grant_id);
    let cap = scenario.take_shared<RoyaltyGrantOwnerCap>();
    destroy(grant.cancel(cap));
    abort
}

// === Reclaim ===

#[test]
fun reclaim_returns_the_stake_and_deletes_the_grant() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, FULL);
    next_at(&mut scenario, OWNER, ENDS_AT);
    let grant = take_grant(&scenario, grant_id);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let root = take_root(&scenario);
    let owner_cap = owner_cap(&scenario, OWNER, grant_id);
    let owner_cap_id = object::id(&owner_cap);
    let stake_id = object::id(grant.stake());
    let stake = grant.reclaim(owner_cap, &mut pool, &root);
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    assert_eq!(object::id(&stake), stake_id);
    assert_eq!(stake.value(), SHARES);
    assert_eq!(stake.pool_ids(), vector[pool_id]);
    let reclaimed = event::events_by_type<RoyaltyGrantReclaimedEvent>();
    assert_eq!(reclaimed.length(), 1);
    let (
        event_grant_id,
        event_stake_id,
    ) = royalty_grant::royalty_grant_reclaimed_fields_for_testing(&reclaimed[0]);
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(event_stake_id, stake_id);
    transfer::public_transfer(stake, OWNER);
    let effects = scenario.next_tx(OWNER);
    assert!(effects.deleted().contains(&grant_id));
    assert!(effects.deleted().contains(&owner_cap_id));
    assert!(!test_scenario::has_most_recent_shared<RoyaltyGrant<CURRENCY>>());
    let stake = scenario.take_from_sender_by_id<RoyaltyPoolStake>(stake_id);
    let pool = take_pool<CURRENCY>(&scenario, pool_id);
    assert_eq!(pool.staked_shares(), SHARES);
    scenario.return_to_sender(stake);
    test_scenario::return_shared(pool);
    test_scenario::end(scenario);
}

#[test]
fun reclaim_in_the_same_tx_as_the_final_sweep() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    sweep_value(&mut scenario, grant_id, pool_id, 600);
    assert_reclaimable(&mut scenario, grant_id, false);
    deposit(&mut scenario, pool_id, 400);
    scenario.next_tx(OWNER);
    let mut grant = take_grant(&scenario, grant_id);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let root = take_root(&scenario);
    assert_eq!(grant.sweep(&mut pool, &root), 400);
    let cap = owner_cap(&scenario, OWNER, grant_id);
    assert!(grant.is_reclaimable());
    assert!(grant.is_ended());
    let stake = grant.reclaim(cap, &mut pool, &root);
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    assert_eq!(stake.value(), SHARES);
    assert_eq!(stake.pool_ids(), vector[pool_id]);
    destroy(stake);
    let effects = scenario.next_tx(STRANGER);
    assert!(effects.deleted().contains(&grant_id));
    assert_settled(&mut scenario, REPAYMENT_VALUE, 0);
    test_scenario::end(scenario);
}

#[test]
fun reclaim_directly_at_term_end_pays_recipient_in_window_royalties() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, HALF);
    // Royalties accrue right before ends_at_ms, with no prior sweep
    next_at(&mut scenario, STRANGER, ENDS_AT - 1);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    pool.deposit(payment(600));
    test_scenario::return_shared(pool);
    // Owner calls reclaim directly at ENDS_AT without a prior sweep
    next_at(&mut scenario, OWNER, ENDS_AT);
    let grant = take_grant(&scenario, grant_id);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let root = take_root(&scenario);
    let cap = owner_cap(&scenario, OWNER, grant_id);
    let stake = grant.reclaim(cap, &mut pool, &root);
    assert_eq!(pool.pending_royalties(&stake), 0);
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    let swept = event::events_by_type<RoyaltyGrantSweptEvent<CURRENCY>>();
    assert_eq!(swept.length(), 1);
    assert_swept(&swept[0], grant_id, pool_id, 300, 300, 0);
    let ended = event::events_by_type<RoyaltyGrantEndedEvent>();
    assert_eq!(ended.length(), 1);
    let (ended_grant_id, ended_at_ms) = royalty_grant::royalty_grant_ended_fields_for_testing(
        &ended[0],
    );
    assert_eq!(ended_grant_id, grant_id);
    assert_eq!(ended_at_ms, ENDS_AT);
    assert_eq!(event::events_by_type<RoyaltyGrantReclaimedEvent>().length(), 1);
    destroy(stake);
    assert_settled(&mut scenario, 300, 300);
    test_scenario::end(scenario);
}

#[test]
fun reclaim_directly_at_term_end_caps_recipient_at_remaining_repayment() {
    let mut scenario = begin();
    let (grant_id, pool_id) = capped_term(&mut scenario, FULL);
    sweep_value(&mut scenario, grant_id, pool_id, 700);
    // 500 accrues before ends_at_ms; only 300 remains on repayment_value
    deposit(&mut scenario, pool_id, 500);
    next_at(&mut scenario, OWNER, ENDS_AT);
    let grant = take_grant(&scenario, grant_id);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let root = take_root(&scenario);
    let cap = owner_cap(&scenario, OWNER, grant_id);
    let stake = grant.reclaim(cap, &mut pool, &root);
    assert_eq!(pool.pending_royalties(&stake), 0);
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    let swept = event::events_by_type<RoyaltyGrantSweptEvent<CURRENCY>>();
    assert_eq!(swept.length(), 1);
    assert_swept(&swept[0], grant_id, pool_id, 300, 200, REPAYMENT_VALUE);
    let ended = event::events_by_type<RoyaltyGrantEndedEvent>();
    assert_eq!(ended.length(), 1);
    let (ended_grant_id, ended_at_ms) = royalty_grant::royalty_grant_ended_fields_for_testing(
        &ended[0],
    );
    assert_eq!(ended_grant_id, grant_id);
    assert_eq!(ended_at_ms, ENDS_AT);
    destroy(stake);
    assert_settled(&mut scenario, REPAYMENT_VALUE, 200);
    test_scenario::end(scenario);
}

#[test]
fun reclaim_while_ended_sweeps_post_expiry_royalties_to_owner() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, FULL);
    deposit(&mut scenario, pool_id, 300);
    sweep_at(&mut scenario, grant_id, pool_id, ENDS_AT);
    // Additional royalties accrue after the grant ended
    deposit(&mut scenario, pool_id, 450);
    reclaim_at(&mut scenario, grant_id, pool_id, OWNER, ENDS_AT + 100);
    assert_settled(&mut scenario, 300, 450);
    test_scenario::end(scenario);
}

#[test]
fun reclaim_at_term_end_returns_the_registered_stake() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, FULL);
    assert_reclaimable_at(&mut scenario, grant_id, ENDS_AT - 1, false);
    assert_reclaimable_at(&mut scenario, grant_id, ENDS_AT, true);
    reclaim(&mut scenario, grant_id, pool_id, OWNER);
    test_scenario::end(scenario);
}

#[test]
fun reclaim_at_term_end_before_repayment_value() {
    let mut scenario = begin();
    let (grant_id, pool_id) = capped_term(&mut scenario, FULL);
    sweep_value(&mut scenario, grant_id, pool_id, 300);
    assert_reclaimable_at(&mut scenario, grant_id, ENDS_AT - 1, false);
    reclaim_at(&mut scenario, grant_id, pool_id, OWNER, ENDS_AT);
    assert_settled(&mut scenario, 300, 0);
    test_scenario::end(scenario);
}

#[test]
fun reclaim_at_repayment_value_before_term_end() {
    let mut scenario = begin();
    let (grant_id, pool_id) = capped_term(&mut scenario, FULL);
    sweep_value(&mut scenario, grant_id, pool_id, REPAYMENT_VALUE);
    reclaim(&mut scenario, grant_id, pool_id, OWNER);
    assert_settled(&mut scenario, REPAYMENT_VALUE, 0);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_grant::ENotReclaimable)]
fun reclaim_rejects_before_terms_are_met() {
    let mut scenario = begin();
    let (grant_id, pool_id) = capped_term(&mut scenario, FULL);
    sweep_value(&mut scenario, grant_id, pool_id, REPAYMENT_VALUE - 1);
    reclaim_at(&mut scenario, grant_id, pool_id, OWNER, ENDS_AT - 1);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::ENotReclaimable)]
fun reclaim_rejects_a_pending_grant() {
    let mut scenario = begin();
    let (grant_id, pool_id) = pending(&mut scenario, FULL, option::none(), option::some(DURATION));
    reclaim_at(&mut scenario, grant_id, pool_id, OWNER, MAX_MS);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EUnauthorized)]
fun reclaim_rejects_the_owner_cap_of_another_grant() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, FULL);
    let (other_grant_id, _) = granted(&mut scenario, FULL, option::none(), option::some(DURATION));
    next_at(&mut scenario, OWNER, ENDS_AT);
    let grant = take_grant(&scenario, grant_id);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let root = take_root(&scenario);
    let other_owner_cap = owner_cap(&scenario, OWNER, other_grant_id);
    destroy(grant.reclaim(other_owner_cap, &mut pool, &root));
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EWrongPool)]
fun reclaim_with_another_pool_aborts() {
    let mut scenario = begin();
    let (grant_id, _) = term(&mut scenario, FULL);
    let other_pool_id = new_pool<CURRENCY>(&mut scenario);
    next_at(&mut scenario, OWNER, ENDS_AT);
    let grant = take_grant(&scenario, grant_id);
    let mut foreign_pool = take_pool<CURRENCY>(&scenario, other_pool_id);
    let root = take_root(&scenario);
    let cap = owner_cap(&scenario, OWNER, grant_id);
    destroy(grant.reclaim(cap, &mut foreign_pool, &root));
    abort
}

#[test, expected_failure(abort_code = derived_object::ESharedObjectRelease)]
fun reclaim_rejects_a_shared_owner_cap() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    next_at(&mut scenario, OWNER, NOW);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let stake = new_stake(&mut scenario, SHARES);
    let root = take_root(&scenario);
    let (grant, owner_cap, recipient_cap) = royalty_grant::new_active(
        &mut pool,
        stake,
        OWNER,
        RECIPIENT,
        terms(FULL, option::none(), option::some(DURATION)),
        &root,
        scenario.ctx(),
    );
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    let grant_id = object::id(&grant);
    transfer::public_share_object(owner_cap);
    royalty_grant::destroy_recipient_cap(recipient_cap);
    grant.share();
    next_at(&mut scenario, OWNER, ENDS_AT);
    let grant = take_grant(&scenario, grant_id);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let root = take_root(&scenario);
    let cap = scenario.take_shared<RoyaltyGrantOwnerCap>();
    destroy(grant.reclaim(cap, &mut pool, &root));
    abort
}

#[test, expected_failure(abort_code = royalty_grant::ENotPending)]
fun cancel_rejects_an_ended_grant() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    sweep_value(&mut scenario, grant_id, pool_id, REPAYMENT_VALUE);
    cancel_with(&mut scenario, grant_id, grant_id);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::ENotPending)]
fun activate_rejects_an_ended_grant() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    sweep_value(&mut scenario, grant_id, pool_id, REPAYMENT_VALUE);
    activate(&mut scenario, RECIPIENT, grant_id, pool_id);
    abort
}

#[test]
fun state_view_reflects_pending_active_and_ended() {
    let mut scenario = begin();
    let (grant_id, pool_id) = pending(&mut scenario, FULL, option::none(), option::some(DURATION));
    let (other_grant_id, _) = pending(&mut scenario, FULL, option::none(), option::some(DURATION));
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    let other_grant = take_grant(&scenario, other_grant_id);
    assert_eq!(*grant.state(), *other_grant.state());
    let pending_state = *grant.state();
    test_scenario::return_shared(other_grant);
    test_scenario::return_shared(grant);
    activate_at(&mut scenario, RECIPIENT, grant_id, pool_id, NOW);
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert!(grant.state() != &pending_state);
    let active_state = *grant.state();
    test_scenario::return_shared(grant);
    sweep_at(&mut scenario, grant_id, pool_id, ENDS_AT);
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert!(grant.state() != &pending_state);
    assert!(grant.state() != &active_state);
    assert!(grant.is_ended());
    test_scenario::return_shared(grant);
    test_scenario::end(scenario);
}

// === Address Changes ===

#[test]
fun new_recipient_receives_sweeps_and_buyout() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    scenario.next_tx(RECIPIENT);
    let mut grant = take_grant(&scenario, grant_id);
    let cap = recipient_cap(&scenario, RECIPIENT, grant_id);
    grant.set_recipient(&cap, NEW_RECIPIENT);
    assert_eq!(grant.recipient(), NEW_RECIPIENT);
    test_scenario::return_shared(grant);
    test_scenario::return_to_address(RECIPIENT, cap);
    let changed = event::events_by_type<RoyaltyGrantRecipientSetEvent>();
    assert_eq!(changed.length(), 1);
    let (event_grant_id, recipient) = royalty_grant::royalty_grant_recipient_set_fields_for_testing(
        &changed[0],
    );
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(recipient, NEW_RECIPIENT);
    sweep_value(&mut scenario, grant_id, pool_id, 300);
    buyout(&mut scenario, grant_id, 700);
    reclaim(&mut scenario, grant_id, pool_id, OWNER);
    assert_settled(&mut scenario, 0, 0);
    assert_eq!(test_scenario::settled_balance<CURRENCY>(NEW_RECIPIENT), REPAYMENT_VALUE);
    test_scenario::end(scenario);
}

#[test]
fun new_owner_receives_sweeps_and_reclaims_with_the_transferred_cap() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    scenario.next_tx(OWNER);
    let mut grant = take_grant(&scenario, grant_id);
    let cap = owner_cap(&scenario, OWNER, grant_id);
    grant.set_owner(&cap, NEW_OWNER);
    assert_eq!(grant.owner(), NEW_OWNER);
    test_scenario::return_shared(grant);
    transfer::public_transfer(cap, NEW_OWNER);
    let changed = event::events_by_type<RoyaltyGrantOwnerSetEvent>();
    assert_eq!(changed.length(), 1);
    let (event_grant_id, owner) = royalty_grant::royalty_grant_owner_set_fields_for_testing(
        &changed[0],
    );
    assert_eq!(event_grant_id, grant_id);
    assert_eq!(owner, NEW_OWNER);
    let swept = sweep_value(&mut scenario, grant_id, pool_id, REPAYMENT_VALUE + 200);
    assert_swept(&swept[0], grant_id, pool_id, REPAYMENT_VALUE, 200, REPAYMENT_VALUE);
    reclaim(&mut scenario, grant_id, pool_id, NEW_OWNER);
    assert_settled(&mut scenario, REPAYMENT_VALUE, 0);
    assert_eq!(test_scenario::settled_balance<CURRENCY>(NEW_OWNER), 200);
    test_scenario::end(scenario);
}

#[test]
fun setting_the_same_address_is_silent() {
    let mut scenario = begin();
    let (grant_id, _) = recoup(&mut scenario);
    scenario.next_tx(OWNER);
    let mut grant = take_grant(&scenario, grant_id);
    let owner = owner_cap(&scenario, OWNER, grant_id);
    let recipient = recipient_cap(&scenario, RECIPIENT, grant_id);
    let events_before = event::num_events();
    grant.set_owner(&owner, OWNER);
    grant.set_recipient(&recipient, RECIPIENT);
    assert_eq!(event::num_events(), events_before);
    test_scenario::return_shared(grant);
    test_scenario::return_to_address(OWNER, owner);
    royalty_grant::destroy_recipient_cap(recipient);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_grant::EUnauthorized)]
fun another_grants_owner_cap_cannot_set_owner() {
    let mut scenario = begin();
    let (grant_id, _) = recoup(&mut scenario);
    let (other_grant_id, _) = recoup(&mut scenario);
    scenario.next_tx(OWNER);
    let mut grant = take_grant(&scenario, grant_id);
    let cap = owner_cap(&scenario, OWNER, other_grant_id);
    grant.set_owner(&cap, STRANGER);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EUnauthorized)]
fun another_grants_owner_cap_cannot_set_owner_to_same_address() {
    let mut scenario = begin();
    let (grant_id, _) = recoup(&mut scenario);
    let (other_grant_id, _) = recoup(&mut scenario);
    scenario.next_tx(OWNER);
    let mut grant = take_grant(&scenario, grant_id);
    let cap = owner_cap(&scenario, OWNER, other_grant_id);
    grant.set_owner(&cap, OWNER);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EUnauthorized)]
fun another_grants_recipient_cap_cannot_set_recipient() {
    let mut scenario = begin();
    let (grant_id, _) = recoup(&mut scenario);
    let (other_grant_id, _) = recoup(&mut scenario);
    scenario.next_tx(RECIPIENT);
    let mut grant = take_grant(&scenario, grant_id);
    let cap = recipient_cap(&scenario, RECIPIENT, other_grant_id);
    grant.set_recipient(&cap, STRANGER);
    abort
}

#[test, expected_failure(abort_code = royalty_grant::EUnauthorized)]
fun another_grants_recipient_cap_cannot_set_recipient_to_same_address() {
    let mut scenario = begin();
    let (grant_id, _) = recoup(&mut scenario);
    let (other_grant_id, _) = recoup(&mut scenario);
    scenario.next_tx(RECIPIENT);
    let mut grant = take_grant(&scenario, grant_id);
    let cap = recipient_cap(&scenario, RECIPIENT, other_grant_id);
    grant.set_recipient(&cap, RECIPIENT);
    abort
}

// === Security: pool and issuance binding ===

#[test]
fun grant_exposes_its_pool_id() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    let grant_id = grant_in(
        &mut scenario,
        pool_id,
        HALF,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert_eq!(grant.pool_id(), pool_id);
    test_scenario::return_shared(grant);
    scenario.end();
}

#[test, expected_failure(abort_code = royalty_grant::EWrongPool)]
fun activate_with_another_pool_aborts() {
    let mut scenario = begin();
    let pool_a = new_pool<CURRENCY>(&mut scenario);
    let pool_b = new_pool<CURRENCY>(&mut scenario);
    let grant_id = grant_in(
        &mut scenario,
        pool_a,
        HALF,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    scenario.next_tx(STRANGER);
    let mut pool = take_pool<CURRENCY>(&scenario, pool_a);
    pool.deposit(payment(ROYALTY_VALUE));
    test_scenario::return_shared(pool);
    scenario.next_tx(RECIPIENT);
    let mut grant = take_grant(&scenario, grant_id);
    let mut foreign_pool = take_pool<CURRENCY>(&scenario, pool_b);
    let root = take_root(&scenario);
    let cap = grant.activate(&mut foreign_pool, &root, scenario.ctx());
    destroy(cap);
    test_scenario::return_shared(root);
    test_scenario::return_shared(foreign_pool);
    test_scenario::return_shared(grant);
    scenario.end();
}

#[test, expected_failure(abort_code = royalty_grant::EWrongPool)]
fun sweep_with_another_pool_aborts() {
    let mut scenario = begin();
    let pool_a = new_pool<CURRENCY>(&mut scenario);
    let pool_b = new_pool<CURRENCY>(&mut scenario);
    let grant_id = grant_in(
        &mut scenario,
        pool_a,
        HALF,
        option::some(REPAYMENT_VALUE),
        option::none(),
    );
    scenario.next_tx(STRANGER);
    let mut grant = take_grant(&scenario, grant_id);
    let mut foreign_pool = take_pool<CURRENCY>(&scenario, pool_b);
    let root = take_root(&scenario);
    grant.sweep(&mut foreign_pool, &root);
    test_scenario::return_shared(root);
    test_scenario::return_shared(foreign_pool);
    test_scenario::return_shared(grant);
    scenario.end();
}

#[test, expected_failure(abort_code = royalty_pool::EWrongIssuance)]
fun new_with_stake_of_another_issuance_aborts() {
    let mut scenario = begin();
    let pool_id = new_pool<CURRENCY>(&mut scenario);
    scenario.next_tx(OWNER);
    let mut other_parent = object::new(scenario.ctx());
    let (other_issuance, other_shares) = issuance::new(&mut other_parent, SUPPLY, 6);
    let foreign_stake = royalty_pool_stake::new(other_shares, scenario.ctx());
    let mut pool = take_pool<CURRENCY>(&scenario, pool_id);
    let root = take_root(&scenario);
    let (grant, owner_cap) = royalty_grant::new(
        &mut pool,
        foreign_stake,
        OWNER,
        RECIPIENT,
        terms(HALF, option::some(REPAYMENT_VALUE), option::none()),
        &root,
        scenario.ctx(),
    );
    destroy(grant);
    destroy(owner_cap);
    destroy(other_issuance);
    destroy(other_parent);
    test_scenario::return_shared(root);
    test_scenario::return_shared(pool);
    scenario.end();
}

#[test]
fun partial_grant_carries_fractions_then_stops_at_the_cap() {
    let mut scenario = begin();
    let (grant_id, pool_id) = granted(&mut scenario, 3_333, option::some(5), option::none());
    let amounts = vector[3, 4, 10, 7];
    let shares = vector[0, 2, 3, 0];
    let cumulative = vector[0, 2, 5, 5];
    4u64.do!(|i| {
        let swept = sweep_value(&mut scenario, grant_id, pool_id, amounts[i]);
        assert_swept(
            &swept[0], grant_id, pool_id, shares[i], amounts[i] - shares[i], cumulative[i],
        );
    });
    assert_reclaimable(&mut scenario, grant_id, true);
    assert_settled(&mut scenario, 5, 19);
    scenario.end();
}

#[test]
fun empty_sweep_after_repayment_keeps_the_grant_reclaimable() {
    let mut scenario = begin();
    let (grant_id, pool_id) = recoup(&mut scenario);
    sweep_value(&mut scenario, grant_id, pool_id, REPAYMENT_VALUE);
    assert!(sweep(&mut scenario, grant_id, pool_id).is_empty());
    assert_reclaimable(&mut scenario, grant_id, true);
    assert_settled(&mut scenario, REPAYMENT_VALUE, 0);
    scenario.end();
}

#[test]
fun empty_sweeps_around_term_end_emit_one_end_event() {
    let mut scenario = begin();
    let (grant_id, pool_id) = term(&mut scenario, HALF);
    assert!(sweep_at(&mut scenario, grant_id, pool_id, ENDS_AT - 1).is_empty());
    assert!(event::events_by_type<RoyaltyGrantEndedEvent>().is_empty());
    assert!(sweep_at(&mut scenario, grant_id, pool_id, ENDS_AT).is_empty());
    assert_eq!(event::events_by_type<RoyaltyGrantEndedEvent>().length(), 1);
    assert!(sweep_at(&mut scenario, grant_id, pool_id, ENDS_AT + 1).is_empty());
    assert!(event::events_by_type<RoyaltyGrantEndedEvent>().is_empty());
    scenario.end();
}

#[test]
fun empty_sweep_keeps_an_unactivated_grant_pending() {
    let mut scenario = begin();
    let (grant_id, pool_id) = pending(&mut scenario, HALF, option::none(), option::some(DURATION));
    assert!(sweep(&mut scenario, grant_id, pool_id).is_empty());
    scenario.next_tx(STRANGER);
    let grant = take_grant(&scenario, grant_id);
    assert!(grant.is_pending());
    assert!(!grant.is_reclaimable());
    test_scenario::return_shared(grant);
    scenario.end();
}
