// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module royalty_pool::royalty_pool_tests;

use composition_share::composition_share;
use miso_music::{composition, recording, release};
use recording_share::recording_share;
use royalty_pool::{
    royalty_pool::{
        Self,
        RoyaltyPool,
        RoyaltyPoolCreatedEvent,
        RoyaltyDepositedEvent,
        RoyaltyPoolStakeRegisteredEvent,
        RoyaltyPoolStakeUnregisteredEvent,
        RoyaltyClaimedEvent,
    },
    royalty_pool_stake::{
        Self,
        RoyaltyPoolStake,
        RoyaltyPoolStakeCreatedEvent,
        RoyaltyPoolStakeDestroyedEvent,
    }
};
use share::{issuance::{Self, Issuance}, share::Share};
use std::{u64, unit_test::{assert_eq, destroy}};
use sui::{
    accumulator::{Self, AccumulatorRoot},
    balance,
    coin::{Self, Coin},
    derived_object,
    event,
    test_scenario::{Self, Scenario}
};

// === Test types ===

const ALICE: address = @0xA1;
const STRANGER: address = @0x51;

const T0: u64 = 1_000;
const SUPPLY: u64 = 100_000_000_000_000;

public struct ShareSupply has key {
    id: UID,
    shares: Share,
}
public struct TEST_CURRENCY() has drop;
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
    scenario.next_tx(ALICE);
    scenario
}

fun take_root(scenario: &Scenario): AccumulatorRoot {
    scenario.take_shared<AccumulatorRoot>()
}

fun next_tx_at(scenario: &mut Scenario, ms: u64) {
    let builder = scenario.ctx_builder().set_clock_timestamp(ms);
    scenario.next_with_context(builder);
}

fun new_pool<Currency>(scenario: &Scenario, parent: &mut UID): RoyaltyPool<Currency> {
    let issuance = scenario.take_immutable<Issuance>();
    let pool = royalty_pool::new_for_testing<Currency>(parent, &issuance);
    test_scenario::return_immutable(issuance);
    pool
}

fun split_shares(scenario: &Scenario, amount: u64): Share {
    let mut supply = scenario.take_shared<ShareSupply>();
    let out = supply.shares.split(amount);
    test_scenario::return_shared(supply);
    out
}

fun unregister<Currency>(
    pool: &mut RoyaltyPool<Currency>,
    s: &mut RoyaltyPoolStake,
    root: &AccumulatorRoot,
): u64 {
    balance::destroy_for_testing(pool.unregister_stake(s, root))
}

fun create_pool(scenario: &mut Scenario): ID {
    scenario.next_tx(ALICE);
    let mut parent = object::new(scenario.ctx());
    let pool = new_pool<TEST_CURRENCY>(scenario, &mut parent);
    let pool_id = object::id(&pool);
    pool.share();
    destroy(parent);
    pool_id
}

fun send_to_pool<Currency>(scenario: &mut Scenario, pool_id: ID, value: u64) {
    scenario.next_tx(ALICE);
    let mut pool = scenario.take_shared_by_id<RoyaltyPool<Currency>>(pool_id);
    pool.deposit(balance::create_for_testing<Currency>(value));
    test_scenario::return_shared(pool);
}

fun new_stake(scenario: &mut Scenario, amount: u64): RoyaltyPoolStake {
    scenario.next_tx(ALICE);
    let shares = split_shares(scenario, amount);
    royalty_pool_stake::new(shares, scenario.ctx())
}

fun take_pool(scenario: &Scenario, pool_id: ID): RoyaltyPool<TEST_CURRENCY> {
    scenario.take_shared_by_id(pool_id)
}

// === RoyaltyPoolStake CRUD ===

#[test]
fun stake_round_trip() {
    let mut ctx = tx_context::dummy();
    let mut parent = object::new(&mut ctx);
    let (issuance, mut all) = issuance::new(&mut parent, SUPPLY, 6);
    let issuance_id = object::id(&issuance);
    let stake = royalty_pool_stake::new(all.split(100), &mut ctx);
    let stake_id = object::id(&stake);
    let created = event::events_by_type<RoyaltyPoolStakeCreatedEvent>();
    assert_eq!(created.length(), 1);
    let (
        created_id,
        created_issuance_id,
        shares,
    ) = royalty_pool_stake::royalty_pool_stake_created_fields_for_testing(&created[0]);
    assert_eq!(created_id, stake_id);
    assert_eq!(created_issuance_id, issuance_id);
    assert_eq!(shares, 100);
    assert_eq!(stake.issuance_id(), issuance_id);
    assert_eq!(stake.value(), 100);
    let recovered = royalty_pool_stake::destroy(stake);
    let destroyed = event::events_by_type<RoyaltyPoolStakeDestroyedEvent>();
    assert_eq!(destroyed.length(), 1);
    let (
        destroyed_id,
        destroyed_issuance_id,
        destroyed_shares,
    ) = royalty_pool_stake::royalty_pool_stake_destroyed_fields_for_testing(&destroyed[0]);
    assert_eq!(destroyed_id, stake_id);
    assert_eq!(destroyed_issuance_id, issuance_id);
    assert_eq!(destroyed_shares, 100);
    destroy(recovered);
    destroy(all);
    destroy(issuance);
    destroy(parent);
}

#[test, expected_failure(abort_code = royalty_pool_stake::EZeroShares)]
fun stake_rejects_zero_shares() {
    let mut ctx = tx_context::dummy();
    let mut parent = object::new(&mut ctx);
    let (issuance, all) = issuance::new(&mut parent, SUPPLY, 6);
    let stake = royalty_pool_stake::new(issuance.zero(), &mut ctx);
    let recovered = royalty_pool_stake::destroy(stake);
    destroy(recovered);
    destroy(all);
    destroy(issuance);
    destroy(parent);
}

// === Core register → deposit → claim → unregister flow ===

#[test]
fun single_staker_claims_full_deposit() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    assert_eq!(pool.staked_shares(), 100);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 1_000);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    assert_eq!(pool.balance_value(), 1_000);
    let royalty = pool.claim_royalties(&mut s);
    assert_eq!(royalty.value(), 1_000);
    assert_eq!(pool.balance_value(), 0);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    assert_eq!(pool.staked_shares(), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    balance::destroy_for_testing(royalty);
    test_scenario::end(scenario);
}

#[test]
fun two_stakes_proportional_split() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut a = new_stake(&mut scenario, 100);
    let mut b = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut a, &root);
    pool.register_stake(&mut b, &root);
    assert_eq!(pool.staked_shares(), 200);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 1_000);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let r_a = pool.claim_royalties(&mut a);
    let r_b = pool.claim_royalties(&mut b);
    assert_eq!(r_a.value(), 500);
    assert_eq!(r_b.value(), 500);
    assert_eq!(pool.balance_value(), 0);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut a, &root), 0);
    assert_eq!(unregister(&mut pool, &mut b, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(a));
    destroy(royalty_pool_stake::destroy(b));
    balance::destroy_for_testing(r_a);
    balance::destroy_for_testing(r_b);
    test_scenario::end(scenario);
}

#[test]
fun unequal_stakes_proportional_split() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut a = new_stake(&mut scenario, 300);
    let mut b = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut a, &root);
    pool.register_stake(&mut b, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 1_000);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let r_a = pool.claim_royalties(&mut a);
    let r_b = pool.claim_royalties(&mut b);
    assert_eq!(r_a.value(), 750);
    assert_eq!(r_b.value(), 250);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut a, &root), 0);
    assert_eq!(unregister(&mut pool, &mut b, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(a));
    destroy(royalty_pool_stake::destroy(b));
    balance::destroy_for_testing(r_a);
    balance::destroy_for_testing(r_b);
    test_scenario::end(scenario);
}

#[test]
fun claim_twice_second_yields_zero() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 500);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let r1 = pool.claim_royalties(&mut s);
    let r2 = pool.claim_royalties(&mut s);
    assert_eq!(r1.value(), 500);
    assert_eq!(r2.value(), 0);
    assert_eq!(event::events_by_type<RoyaltyClaimedEvent<TEST_CURRENCY>>().length(), 1);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    balance::destroy_for_testing(r1);
    balance::destroy_for_testing(r2);
    test_scenario::end(scenario);
}

#[test]
fun claim_pays_only_delta_since_last_claim() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 500);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let r1 = pool.claim_royalties(&mut s);
    test_scenario::return_shared(pool);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 200);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let r2 = pool.claim_royalties(&mut s);
    assert_eq!(r1.value(), 500);
    assert_eq!(r2.value(), 200);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    balance::destroy_for_testing(r1);
    balance::destroy_for_testing(r2);
    test_scenario::end(scenario);
}

#[test]
fun re_register_after_destroy_no_retroactive_earnings() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut a = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut a, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 500);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let r1 = pool.claim_royalties(&mut a);
    assert_eq!(r1.value(), 500);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut a, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    let recovered = royalty_pool_stake::destroy(a);
    let mut b = royalty_pool_stake::new(recovered, scenario.ctx());
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut b, &root);
    let r2 = pool.claim_royalties(&mut b);
    assert_eq!(r2.value(), 0);
    assert_eq!(unregister(&mut pool, &mut b, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(b));
    balance::destroy_for_testing(r1);
    balance::destroy_for_testing(r2);
    test_scenario::end(scenario);
}

// === Abort paths ===

#[test, expected_failure(abort_code = royalty_pool::ENoStakedShares)]
fun deposit_aborts_with_zero_staked_shares() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 100);
    test_scenario::end(scenario);
}

#[test]
fun zero_deposit_is_a_noop() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    pool.deposit(balance::zero<TEST_CURRENCY>());
    assert_eq!(event::num_events(), 0);
    test_scenario::return_shared(pool);
    let mut s = new_stake(&mut scenario, 3);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(10));
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let index = pool.cumulative_royalty_per_share();
    let remainder = pool.remainder_for_testing();
    assert!(remainder > 0);
    pool.deposit(balance::zero<TEST_CURRENCY>());
    assert_eq!(event::events_by_type<RoyaltyDepositedEvent<TEST_CURRENCY>>().length(), 0);
    assert_eq!(event::num_events(), 0);
    assert_eq!(pool.balance_value(), 10);
    assert_eq!(pool.cumulative_royalty_per_share(), index);
    assert_eq!(pool.remainder_for_testing(), remainder);
    assert_eq!(pool.pending_royalties(&s), 9);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 9);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_pool::EStakeAlreadyRegistered)]
fun register_aborts_if_already_registered() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    pool.register_stake(&mut s, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_pool::ERegistrationNotFound)]
fun claim_aborts_if_unregistered() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let r = pool.claim_royalties(&mut s);
    balance::destroy_for_testing(r);
    test_scenario::return_shared(pool);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_pool::ERegistrationNotFound)]
fun unregister_aborts_if_unregistered() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

// === Unregister payout ===

#[test]
fun unregister_pays_unclaimed_royalties() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut a = new_stake(&mut scenario, 300);
    let mut b = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut a, &root);
    pool.register_stake(&mut b, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 500);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    assert_eq!(pool.pending_royalties(&a), 375);
    assert_eq!(unregister(&mut pool, &mut a, &root), 375);
    assert!(!a.has_registration(pool_id));
    assert_eq!(pool.balance_value(), 125);
    assert_eq!(pool.staked_shares(), 100);
    let unregistered = event::events_by_type<RoyaltyPoolStakeUnregisteredEvent<TEST_CURRENCY>>();
    assert_eq!(unregistered.length(), 1);
    let (
        event_pool_id,
        event_stake_id,
        shares,
        value,
        balance,
        staked_shares,
    ) = royalty_pool::royalty_pool_stake_unregistered_fields_for_testing(&unregistered[0]);
    assert_eq!(event_pool_id, pool_id);
    assert_eq!(event_stake_id, object::id(&a));
    assert_eq!(shares, 300);
    assert_eq!(value, 375);
    assert_eq!(balance, 125);
    assert_eq!(staked_shares, 100);
    assert_eq!(event::events_by_type<RoyaltyClaimedEvent<TEST_CURRENCY>>().length(), 0);
    assert_eq!(pool.pending_royalties(&b), 125);
    assert_eq!(unregister(&mut pool, &mut b, &root), 125);
    assert_eq!(pool.balance_value(), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(a));
    destroy(royalty_pool_stake::destroy(b));
    test_scenario::end(scenario);
}

#[test]
fun claim_then_unregister_pays_same_total_as_unregister() {
    let mut scenario = begin();
    let (id_a, id_b) = create_two_pools_same_currency(&mut scenario);
    scenario.next_tx(ALICE);
    let mut x = new_stake(&mut scenario, 3);
    let mut y = new_stake(&mut scenario, 4);
    let mut pool_a = take_pool(&scenario, id_a);
    let mut pool_b = take_pool(&scenario, id_b);
    let root = take_root(&scenario);
    pool_a.register_stake(&mut x, &root);
    pool_a.register_stake(&mut y, &root);
    pool_b.register_stake(&mut x, &root);
    pool_b.register_stake(&mut y, &root);
    pool_a.deposit(balance::create_for_testing<TEST_CURRENCY>(10));
    pool_b.deposit(balance::create_for_testing<TEST_CURRENCY>(10));
    let mut claimed_x = pool_a.claim_royalties(&mut x).destroy_for_testing();
    pool_a.deposit(balance::create_for_testing<TEST_CURRENCY>(7));
    pool_b.deposit(balance::create_for_testing<TEST_CURRENCY>(7));
    claimed_x = claimed_x + pool_a.claim_royalties(&mut x).destroy_for_testing();
    let claimed_y = pool_a.claim_royalties(&mut y).destroy_for_testing();
    pool_a.deposit(balance::create_for_testing<TEST_CURRENCY>(5));
    pool_b.deposit(balance::create_for_testing<TEST_CURRENCY>(5));
    let paid_x_a = claimed_x + unregister(&mut pool_a, &mut x, &root);
    let paid_y_a = claimed_y + unregister(&mut pool_a, &mut y, &root);
    let paid_x_b = unregister(&mut pool_b, &mut x, &root);
    let paid_y_b = unregister(&mut pool_b, &mut y, &root);
    assert_eq!(paid_x_a, 9);
    assert_eq!(paid_x_b, 9);
    assert_eq!(paid_y_a, 12);
    assert_eq!(paid_y_b, 12);
    assert_eq!(pool_a.balance_value(), pool_b.balance_value());
    assert_eq!(pool_a.balance_value(), 1);
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(pool_b);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(x));
    destroy(royalty_pool_stake::destroy(y));
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_pool_stake::EPoolsRegistered)]
fun destroy_aborts_with_active_registrations() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    let b = royalty_pool_stake::destroy(s);
    destroy(b);
    test_scenario::end(scenario);
}

// === Multi-currency on a single stake ===

#[test]
fun two_currencies_same_stake() {
    let mut scenario = begin();
    scenario.next_tx(ALICE);
    let mut parent = object::new(scenario.ctx());
    let issuance = scenario.take_immutable<Issuance>();
    let pool_a = royalty_pool::new_for_testing<TEST_CURRENCY>(&mut parent, &issuance);
    let pool_b = royalty_pool::new_for_testing<OTHER_CURRENCY>(&mut parent, &issuance);
    test_scenario::return_immutable(issuance);
    let id_a = object::id(&pool_a);
    let id_b = object::id(&pool_b);
    pool_a.share();
    pool_b.share();
    destroy(parent);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool_a = scenario.take_shared_by_id<RoyaltyPool<TEST_CURRENCY>>(id_a);
    let mut pool_b = scenario.take_shared_by_id<RoyaltyPool<OTHER_CURRENCY>>(id_b);
    let root = take_root(&scenario);
    pool_a.register_stake(&mut s, &root);
    pool_b.register_stake(&mut s, &root);
    assert!(s.has_registration(id_a));
    assert!(s.has_registration(id_b));
    assert_eq!(s.registration_debt_for_testing(id_a), 0);
    assert_eq!(s.registration_debt_for_testing(id_b), 0);
    let registered = event::events_by_type<RoyaltyPoolStakeRegisteredEvent<TEST_CURRENCY>>();
    let b = event::events_by_type<RoyaltyPoolStakeRegisteredEvent<OTHER_CURRENCY>>();
    assert_eq!(registered.length(), 1);
    assert_eq!(b.length(), 1);
    {
        let (
            pool_id,
            stake_id,
            shares,
            staked_shares,
        ) = royalty_pool::royalty_pool_stake_registered_fields_for_testing(
            &registered[0],
        );
        assert_eq!(pool_id, id_a);
        assert_eq!(stake_id, object::id(&s));
        assert_eq!(shares, 100);
        assert_eq!(staked_shares, 100);
    };
    {
        let (
            pool_id,
            stake_id,
            shares,
            staked_shares,
        ) = royalty_pool::royalty_pool_stake_registered_fields_for_testing(
            &b[0],
        );
        assert_eq!(pool_id, id_b);
        assert_eq!(stake_id, object::id(&s));
        assert_eq!(shares, 100);
        assert_eq!(staked_shares, 100);
    };
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(pool_b);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, id_a, 500);
    send_to_pool<OTHER_CURRENCY>(&mut scenario, id_b, 700);
    scenario.next_tx(ALICE);
    let mut pool_a = scenario.take_shared_by_id<RoyaltyPool<TEST_CURRENCY>>(id_a);
    let mut pool_b = scenario.take_shared_by_id<RoyaltyPool<OTHER_CURRENCY>>(id_b);
    let r_a = pool_a.claim_royalties(&mut s);
    let r_b = pool_b.claim_royalties(&mut s);
    assert_eq!(r_a.value(), 500);
    assert_eq!(r_b.value(), 700);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool_a, &mut s, &root), 0);
    assert_eq!(unregister(&mut pool_b, &mut s, &root), 0);
    assert!(!s.has_registration(id_a));
    assert!(!s.has_registration(id_b));
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(pool_b);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    balance::destroy_for_testing(r_a);
    balance::destroy_for_testing(r_b);
    test_scenario::end(scenario);
}

// === pending_royalties view ===

#[test]
fun pending_royalties_returns_zero_for_unregistered_stake() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let s = new_stake(&mut scenario, 100);
    let pool = take_pool(&scenario, pool_id);
    assert_eq!(pool.pending_royalties(&s), 0);
    test_scenario::return_shared(pool);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

#[test]
fun pending_royalties_matches_subsequent_claim() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 1_234);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let pending = pool.pending_royalties(&s);
    let claimed = pool.claim_royalties(&mut s);
    assert_eq!(pending, claimed.value());
    assert_eq!(pending, 1_234);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    balance::destroy_for_testing(claimed);
    test_scenario::end(scenario);
}

// === Address derivation ===

#[test]
fun derive_address_matches_pool_address() {
    let mut scenario = begin();
    let mut parent = object::new(scenario.ctx());
    let parent_id = parent.to_inner();
    let pool = new_pool<TEST_CURRENCY>(&scenario, &mut parent);
    let pool_address = object::id(&pool).to_address();
    assert_eq!(royalty_pool::derive_address_for_testing<TEST_CURRENCY>(parent_id), pool_address);
    assert!(royalty_pool::derive_address_for_testing<OTHER_CURRENCY>(parent_id) != pool_address);
    pool.share();
    destroy(parent);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = derived_object::EObjectAlreadyExists)]
fun second_pool_same_parent_and_currency_aborts() {
    let mut scenario = begin();
    let mut parent = object::new(scenario.ctx());
    let issuance = scenario.take_immutable<Issuance>();
    let first = royalty_pool::new_for_testing<TEST_CURRENCY>(&mut parent, &issuance);
    let second = royalty_pool::new_for_testing<TEST_CURRENCY>(&mut parent, &issuance);
    test_scenario::return_immutable(issuance);
    first.share();
    second.share();
    destroy(parent);
    test_scenario::end(scenario);
}

#[test]
fun sharing_is_silent_and_preserves_pre_share_state() {
    let mut scenario = begin();
    scenario.next_tx(ALICE);
    let mut parent = object::new(scenario.ctx());
    let mut pool = new_pool<TEST_CURRENCY>(&scenario, &mut parent);
    let pool_id = object::id(&pool);
    let mut s = royalty_pool_stake::new(split_shares(&scenario, 100), scenario.ctx());
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(250));
    let event_count = event::num_events();
    pool.share();
    assert_eq!(event::num_events(), event_count);
    let created = event::events_by_type<RoyaltyPoolCreatedEvent<TEST_CURRENCY>>();
    assert_eq!(created.length(), 1);
    destroy(parent);
    test_scenario::return_shared(root);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let royalty = pool.claim_royalties(&mut s);
    assert_eq!(royalty.value(), 250);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    balance::destroy_for_testing(royalty);
    test_scenario::end(scenario);
}

#[test]
fun event_type_separates_currency() {
    let mut scenario = begin();
    scenario.next_tx(ALICE);
    let mut parent = object::new(scenario.ctx());
    let issuance = scenario.take_immutable<Issuance>();
    let pool_a = royalty_pool::new_for_testing<TEST_CURRENCY>(&mut parent, &issuance);
    let pool_b = royalty_pool::new_for_testing<OTHER_CURRENCY>(&mut parent, &issuance);
    test_scenario::return_immutable(issuance);
    let a = event::events_by_type<RoyaltyPoolCreatedEvent<TEST_CURRENCY>>();
    let b = event::events_by_type<RoyaltyPoolCreatedEvent<OTHER_CURRENCY>>();
    assert_eq!(a.length(), 1);
    assert_eq!(b.length(), 1);
    pool_a.share();
    pool_b.share();
    destroy(parent);
    test_scenario::end(scenario);
}

#[test]
fun work_pools_are_at_their_derived_addresses() {
    let mut scenario = begin();
    let (mut composition, composition_cap) = composition::new_for_testing(scenario.ctx());
    let composition_id = object::id(&composition);
    let (mut recording, recording_cap) = recording::new_for_testing(
        composition_id,
        scenario.ctx(),
    );
    let (comp_issuance, comp_shares) = composition_share::issue(
        &mut composition,
        &composition_cap,
    );
    let (rec_issuance, rec_shares) = recording_share::issue(&mut recording, &recording_cap);
    let composition_pool: RoyaltyPool<TEST_CURRENCY> = royalty_pool::new_for_composition(
        &mut composition,
        &composition_cap,
        &comp_issuance,
    );
    let recording_pool: RoyaltyPool<TEST_CURRENCY> = royalty_pool::new_for_recording(
        &mut recording,
        &recording_cap,
        &rec_issuance,
    );
    let eur_pool: RoyaltyPool<OTHER_CURRENCY> = royalty_pool::new_for_recording(
        &mut recording,
        &recording_cap,
        &rec_issuance,
    );
    let derived = royalty_pool::derive_composition_pool_address<TEST_CURRENCY>(&composition);
    assert_eq!(object::id(&composition_pool).to_address(), derived);
    let derived = royalty_pool::derive_recording_pool_address<TEST_CURRENCY>(&recording);
    assert_eq!(object::id(&recording_pool).to_address(), derived);
    let derived = royalty_pool::derive_recording_pool_address<OTHER_CURRENCY>(&recording);
    assert_eq!(object::id(&eur_pool).to_address(), derived);
    composition_pool.share();
    recording_pool.share();
    eur_pool.share();
    destroy(comp_issuance);
    destroy(comp_shares);
    destroy(rec_issuance);
    destroy(rec_shares);
    destroy(composition);
    destroy(composition_cap);
    destroy(recording);
    destroy(recording_cap);
    test_scenario::end(scenario);
}

#[test]
fun release_recording_pool_addresses_follow_the_tracklist() {
    let mut scenario = begin();
    let first_id = object::id_from_address(@0xC1);
    let second_id = object::id_from_address(@0xC2);
    let (release, release_cap) = release::new_for_testing(
        vector[first_id, second_id],
        scenario.ctx(),
    );
    let addresses = royalty_pool::derive_release_recording_pool_addresses<TEST_CURRENCY>(&release);
    assert_eq!(addresses.length(), 2);
    assert_eq!(addresses[0], royalty_pool::derive_address_for_testing<TEST_CURRENCY>(first_id));
    assert_eq!(addresses[1], royalty_pool::derive_address_for_testing<TEST_CURRENCY>(second_id));
    let other_addresses = royalty_pool::derive_release_recording_pool_addresses<OTHER_CURRENCY>(
        &release,
    );
    assert!(other_addresses[0] != addresses[0]);
    destroy(release);
    destroy(release_cap);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = derived_object::EObjectAlreadyExists)]
fun second_recording_pool_for_a_currency_aborts() {
    let mut scenario = begin();
    let (mut recording, cap) = recording::new_for_testing(
        object::id_from_address(@0xC0),
        scenario.ctx(),
    );
    let (issuance, shares) = recording_share::issue(&mut recording, &cap);
    let first: RoyaltyPool<TEST_CURRENCY> = royalty_pool::new_for_recording(
        &mut recording,
        &cap,
        &issuance,
    );
    let _second: RoyaltyPool<TEST_CURRENCY> = royalty_pool::new_for_recording(
        &mut recording,
        &cap,
        &issuance,
    );
    first.share();
    destroy(issuance);
    destroy(shares);
    abort
}

// === Late register: no retroactive earnings ===

#[test]
fun late_register_no_retroactive_share() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut a = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut a, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 1_000);
    scenario.next_tx(ALICE);
    let mut b = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut b, &root);
    let registered = event::events_by_type<RoyaltyPoolStakeRegisteredEvent<TEST_CURRENCY>>();
    assert_eq!(registered.length(), 1);
    let (
        event_pool_id,
        event_stake_id,
        shares,
        staked_shares,
    ) = royalty_pool::royalty_pool_stake_registered_fields_for_testing(&registered[0]);
    assert_eq!(event_pool_id, pool_id);
    assert_eq!(event_stake_id, object::id(&b));
    assert_eq!(shares, 100);
    assert_eq!(staked_shares, pool.staked_shares());
    assert_eq!(b.registration_debt_for_testing(pool_id), 1_000_000_000_000_000_000_000);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 200);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let r_a = pool.claim_royalties(&mut a);
    let r_b = pool.claim_royalties(&mut b);
    assert_eq!(r_a.value(), 1_100);
    assert_eq!(r_b.value(), 100);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut a, &root), 0);
    assert_eq!(unregister(&mut pool, &mut b, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(a));
    destroy(royalty_pool_stake::destroy(b));
    balance::destroy_for_testing(r_a);
    balance::destroy_for_testing(r_b);
    test_scenario::end(scenario);
}

// === Consumed-index advance: fractional holders preserve credit ===

#[test]
fun fractional_holder_credit_preserved_across_zero_claims() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut a = new_stake(&mut scenario, 100);
    let mut b = new_stake(&mut scenario, 999_900);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut a, &root);
    pool.register_stake(&mut b, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    let mut acc_a = balance::zero<TEST_CURRENCY>();
    100u64.do!(|_| {
        send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 100);
        scenario.next_tx(ALICE);
        let mut pool = take_pool(&scenario, pool_id);
        acc_a.join(pool.claim_royalties(&mut a));
        test_scenario::return_shared(pool);
    });
    assert_eq!(acc_a.value(), 1);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let r_b = pool.claim_royalties(&mut b);
    assert_eq!(r_b.value(), 9_999);
    assert_eq!(pool.balance_value(), 0);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut a, &root), 0);
    assert_eq!(unregister(&mut pool, &mut b, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(a));
    destroy(royalty_pool_stake::destroy(b));
    balance::destroy_for_testing(acc_a);
    balance::destroy_for_testing(r_b);
    test_scenario::end(scenario);
}

#[test]
fun sole_staker_indivisible_deposit_pays_exact_floor() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 6);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, pool_id, 2);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    assert_eq!(pool.cumulative_royalty_per_share(), 333_333_333_333_333_333);
    assert_eq!(pool.remainder_for_testing(), 2);
    let r1 = pool.claim_royalties(&mut s);
    let r2 = pool.claim_royalties(&mut s);
    assert_eq!(r1.value(), 1);
    assert_eq!(r2.value(), 0);
    assert_eq!(pool.balance_value(), 1);
    assert_eq!(pool.pending_royalties(&s), 0);
    let claims = event::events_by_type<RoyaltyClaimedEvent<TEST_CURRENCY>>();
    assert_eq!(claims.length(), 1);
    let (
        event_pool_id,
        event_stake_id,
        value,
        balance,
    ) = royalty_pool::royalty_claimed_fields_for_testing(
        &claims[0],
    );
    assert_eq!(event_pool_id, pool_id);
    assert_eq!(event_stake_id, object::id(&s));
    assert_eq!(value, 1);
    assert_eq!(balance, 1);
    assert_eq!(s.registration_debt_for_testing(pool_id), 1_000_000_000_000_000_000);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    let unregistered = event::events_by_type<RoyaltyPoolStakeUnregisteredEvent<TEST_CURRENCY>>();
    assert_eq!(unregistered.length(), 1);
    let (
        event_pool_id,
        event_stake_id,
        shares,
        value,
        balance,
        staked_shares,
    ) = royalty_pool::royalty_pool_stake_unregistered_fields_for_testing(&unregistered[0]);
    assert_eq!(event_pool_id, pool_id);
    assert_eq!(event_stake_id, object::id(&s));
    assert_eq!(shares, 6);
    assert_eq!(value, 0);
    assert_eq!(balance, 1);
    assert_eq!(staked_shares, 0);
    assert!(!s.has_registration(pool_id));
    assert_eq!(pool.balance_value(), 1);
    assert_eq!(pool.staked_shares(), 0);
    assert_eq!(pool.cumulative_royalty_per_share(), 333_333_333_333_333_333);
    assert_eq!(pool.remainder_for_testing(), 1_000_000_000_000_000_000);
    let scaled_balance = (pool.balance_value() as u256) * 1_000_000_000_000_000_000;
    assert_eq!(scaled_balance, pool.remainder_for_testing() as u256);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    balance::destroy_for_testing(r1);
    balance::destroy_for_testing(r2);
    test_scenario::end(scenario);
}

#[test]
fun widths_across_nineteen_max_deposits() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    let max = u64::max_value!();
    let precision = 1_000_000_000_000_000_000u256;
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 1);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    let mut i = 0u64;
    while (i < 19) {
        scenario.next_tx(ALICE);
        let mut pool = take_pool(&scenario, pool_id);
        pool.deposit(balance::create_for_testing<TEST_CURRENCY>(max));
        let deposits = event::events_by_type<RoyaltyDepositedEvent<TEST_CURRENCY>>();
        assert_eq!(deposits.length(), 1);
        let (
            event_pool_id,
            value,
            balance,
            index,
        ) = royalty_pool::royalty_deposited_fields_for_testing(
            &deposits[0],
        );
        let n = (i + 1) as u256;
        assert_eq!(event_pool_id, pool_id);
        assert_eq!(value, max);
        assert_eq!(balance, max);
        assert_eq!(index, n * (max as u256) * precision);
        assert_eq!(pool.balance_value(), max);
        assert_eq!(pool.staked_shares(), 1);
        assert_eq!(pool.cumulative_royalty_per_share(), n * (max as u256) * precision);
        assert_eq!(pool.remainder_for_testing(), 0);
        assert_eq!(
            s.registration_debt_for_testing(pool_id),
            (i as u256) * (max as u256) * precision,
        );
        let royalty = pool.claim_royalties(&mut s);
        assert_eq!(royalty.value(), max);
        let claims = event::events_by_type<RoyaltyClaimedEvent<TEST_CURRENCY>>();
        assert_eq!(claims.length(), 1);
        let (
            event_pool_id,
            event_stake_id,
            value,
            balance,
        ) = royalty_pool::royalty_claimed_fields_for_testing(
            &claims[0],
        );
        assert_eq!(event_pool_id, pool_id);
        assert_eq!(event_stake_id, object::id(&s));
        assert_eq!(value, max);
        assert_eq!(balance, 0);
        assert_eq!(s.registration_debt_for_testing(pool_id), n * (max as u256) * precision);
        assert_eq!(pool.balance_value(), 0);
        assert_eq!(pool.cumulative_royalty_per_share(), n * (max as u256) * precision);
        test_scenario::return_shared(pool);
        balance::destroy_for_testing(royalty);
        i = i + 1;
    };
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

#[test]
fun fold_with_remainder_and_max_deposits_at_full_supply() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    let max = u64::max_value!();
    let precision = 1_000_000_000_000_000_000u256;
    let staked = 100_000_000_000_000 - 1;
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, staked);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(1));
    assert!(pool.remainder_for_testing() > 0);
    let mut deposited = 1u256;
    let mut paid = 0u256;
    let mut i = 0u64;
    while (i < 3) {
        let value = max - pool.balance_value();
        pool.deposit(balance::create_for_testing<TEST_CURRENCY>(value));
        deposited = deposited + (value as u256);
        assert_eq!(pool.balance_value(), max);
        assert!((pool.remainder_for_testing() as u256) < (staked as u256));
        assert_eq!(
            pool.cumulative_royalty_per_share() * (staked as u256)
                + (pool.remainder_for_testing() as u256),
            deposited * precision,
        );
        let royalty = pool.claim_royalties(&mut s);
        paid = paid + (royalty.value() as u256);
        assert_eq!(
            paid,
            (deposited * precision - (pool.remainder_for_testing() as u256)) / precision,
        );
        balance::destroy_for_testing(royalty);
        i = i + 1;
    };
    unregister(&mut pool, &mut s, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

#[test]
fun re_register_same_stake_no_retroactive_credit() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut a = new_stake(&mut scenario, 100);
    let mut b = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut a, &root);
    pool.register_stake(&mut b, &root);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(1_000));
    assert_eq!(unregister(&mut pool, &mut a, &root), 500);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(1_000));
    pool.register_stake(&mut a, &root);
    assert_eq!(a.registration_debt_for_testing(pool_id), 100 * pool.cumulative_royalty_per_share());
    assert_eq!(pool.pending_royalties(&a), 0);
    assert_eq!(pool.staked_shares(), 200);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(200));
    assert_eq!(unregister(&mut pool, &mut a, &root), 100);
    assert_eq!(unregister(&mut pool, &mut b, &root), 1_600);
    assert_eq!(pool.balance_value(), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(a));
    destroy(royalty_pool_stake::destroy(b));
    test_scenario::end(scenario);
}

// === Recovery paths: receive_coins ===

#[test]
fun receive_coins_converts_without_depositing() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    scenario.next_tx(ALICE);
    let coin = coin::from_balance(
        balance::create_for_testing<TEST_CURRENCY>(500),
        scenario.ctx(),
    );
    let coin_id = object::id(&coin);
    transfer::public_transfer(coin, pool_id.to_address());
    scenario.next_tx(ALICE);
    assert_eq!(
        test_scenario::receivable_object_ids_for_owner_id<Coin<TEST_CURRENCY>>(pool_id),
        vector[coin_id],
    );
    let mut pool = take_pool(&scenario, pool_id);
    let ticket = test_scenario::receiving_ticket_by_id<Coin<TEST_CURRENCY>>(coin_id);
    let value = pool.receive_coins(vector[ticket]);
    assert_eq!(value, 500);
    assert_eq!(event::num_events(), 0);
    assert_eq!(pool.balance_value(), 0);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    scenario.next_tx(ALICE);
    assert_eq!(
        test_scenario::receivable_object_ids_for_owner_id<Coin<TEST_CURRENCY>>(pool_id),
        vector[],
    );
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

#[test]
fun receive_coins_empty_vector_is_noop() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let value = pool.receive_coins(vector[]);
    assert_eq!(value, 0);
    assert_eq!(event::num_events(), 0);
    assert_eq!(pool.balance_value(), 0);
    test_scenario::return_shared(pool);
    test_scenario::end(scenario);
}

#[test]
fun receive_coins_nonempty_zero_value_returns_zero() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let coin = coin::from_balance(
        balance::create_for_testing<TEST_CURRENCY>(0),
        scenario.ctx(),
    );
    let coin_id = object::id(&coin);
    transfer::public_transfer(coin, pool_id.to_address());
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let ticket = test_scenario::receiving_ticket_by_id<Coin<TEST_CURRENCY>>(coin_id);
    assert_eq!(pool.receive_coins(vector[ticket]), 0);
    assert_eq!(pool.balance_value(), 0);
    test_scenario::return_shared(pool);
    scenario.next_tx(ALICE);
    assert_eq!(
        test_scenario::receivable_object_ids_for_owner_id<Coin<TEST_CURRENCY>>(pool_id),
        vector[],
    );
    test_scenario::end(scenario);
}

#[test]
fun receive_coins_batch_consumes_coins() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let coin_a = coin::from_balance(
        balance::create_for_testing<TEST_CURRENCY>(100),
        scenario.ctx(),
    );
    let coin_b = coin::from_balance(
        balance::create_for_testing<TEST_CURRENCY>(200),
        scenario.ctx(),
    );
    let id_a = object::id(&coin_a);
    let id_b = object::id(&coin_b);
    transfer::public_transfer(coin_a, pool_id.to_address());
    transfer::public_transfer(coin_b, pool_id.to_address());
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let ticket_a = test_scenario::receiving_ticket_by_id<Coin<TEST_CURRENCY>>(id_a);
    let ticket_b = test_scenario::receiving_ticket_by_id<Coin<TEST_CURRENCY>>(id_b);
    assert_eq!(pool.receive_coins(vector[ticket_a, ticket_b]), 300);
    assert_eq!(pool.balance_value(), 0);
    test_scenario::return_shared(pool);
    scenario.next_tx(ALICE);
    assert_eq!(
        test_scenario::receivable_object_ids_for_owner_id<Coin<TEST_CURRENCY>>(pool_id),
        vector[],
    );
    test_scenario::end(scenario);
}

// === Recovery paths: settle ===

#[test]
fun settle_with_nothing_settled_is_a_noop() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    next_tx_at(&mut scenario, T0);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    assert_eq!(pool.last_settled_at_ms(), T0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    scenario.next_tx(STRANGER);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    assert_eq!(pool.settle(&root), 0);
    assert_eq!(pool.last_settled_at_ms(), T0 + 1);
    assert_eq!(pool.balance_value(), 0);
    assert_eq!(pool.cumulative_royalty_per_share(), 0);
    assert_eq!(event::events_by_type<RoyaltyDepositedEvent<TEST_CURRENCY>>().length(), 0);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

#[test]
fun settle_with_no_stakers_is_a_noop() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(STRANGER);
    next_tx_at(&mut scenario, T0);
    let mut pool = take_pool(&scenario, pool_id);
    assert_eq!(pool.last_settled_at_ms(), 0);
    let root = take_root(&scenario);
    assert_eq!(pool.settle(&root), 0);
    assert_eq!(pool.last_settled_at_ms(), T0);
    assert_eq!(pool.balance_value(), 0);
    assert_eq!(event::events_by_type<RoyaltyDepositedEvent<TEST_CURRENCY>>().length(), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    test_scenario::end(scenario);
}

// === Settle guard ===

#[test]
fun settle_stamps_once_per_timestamp() {
    let mut scenario = begin();
    let mut parent = object::new(scenario.ctx());
    let mut pool = new_pool<TEST_CURRENCY>(&scenario, &mut parent);
    let mut s = royalty_pool_stake::new(split_shares(&scenario, 100), scenario.ctx());
    next_tx_at(&mut scenario, T0);
    let root = take_root(&scenario);
    assert_eq!(pool.settle(&root), 0);
    assert_eq!(pool.last_settled_at_ms(), T0);
    assert_eq!(pool.settle(&root), 0);
    assert_eq!(pool.last_settled_at_ms(), T0);
    test_scenario::return_shared(root);
    next_tx_at(&mut scenario, T0 + 5);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    assert_eq!(pool.last_settled_at_ms(), T0 + 5);
    test_scenario::return_shared(root);
    next_tx_at(&mut scenario, T0 + 10);
    let root = take_root(&scenario);
    assert_eq!(pool.settle(&root), 0);
    assert_eq!(pool.last_settled_at_ms(), T0 + 10);
    assert_eq!(pool.settle(&root), 0);
    assert_eq!(pool.last_settled_at_ms(), T0 + 10);
    test_scenario::return_shared(root);
    destroy(s);
    destroy(pool);
    destroy(parent);
    test_scenario::end(scenario);
}

#[test]
fun register_and_unregister_stamp_claim_does_not() {
    let mut scenario = begin();
    let mut parent = object::new(scenario.ctx());
    let mut pool = new_pool<TEST_CURRENCY>(&scenario, &mut parent);
    let mut batch = split_shares(&scenario, 200);
    let mut a = royalty_pool_stake::new(batch.split(100), scenario.ctx());
    let mut b = royalty_pool_stake::new(batch, scenario.ctx());
    next_tx_at(&mut scenario, T0);
    let root = take_root(&scenario);
    pool.register_stake(&mut a, &root);
    assert_eq!(pool.last_settled_at_ms(), T0);
    test_scenario::return_shared(root);
    next_tx_at(&mut scenario, T0 + 1);
    let root = take_root(&scenario);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(500));
    assert_eq!(pool.pending_royalties(&a), 500);
    destroy(pool.claim_royalties(&mut a));
    assert_eq!(pool.last_settled_at_ms(), T0);
    pool.settle(&root);
    pool.register_stake(&mut b, &root);
    assert_eq!(pool.last_settled_at_ms(), T0 + 1);
    assert_eq!(pool.staked_shares(), 200);
    test_scenario::return_shared(root);
    next_tx_at(&mut scenario, T0 + 2);
    let root = take_root(&scenario);
    assert_eq!(pool.unregister_stake(&mut a, &root).destroy_for_testing(), 0);
    assert_eq!(pool.last_settled_at_ms(), T0 + 2);
    test_scenario::return_shared(root);
    destroy(a);
    destroy(b);
    destroy(pool);
    destroy(parent);
    test_scenario::end(scenario);
}

#[test]
fun exit_with_unregister_alone() {
    let mut scenario = begin();
    let mut parent = object::new(scenario.ctx());
    let mut pool = new_pool<TEST_CURRENCY>(&scenario, &mut parent);
    let mut s = royalty_pool_stake::new(split_shares(&scenario, 100), scenario.ctx());
    next_tx_at(&mut scenario, T0);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(300));
    test_scenario::return_shared(root);
    next_tx_at(&mut scenario, T0 + 1);
    let root = take_root(&scenario);
    let royalty = pool.unregister_stake(&mut s, &root);
    assert_eq!(royalty.value(), 300);
    assert_eq!(pool.balance_value(), 0);
    assert_eq!(pool.staked_shares(), 0);
    assert_eq!(pool.last_settled_at_ms(), T0 + 1);
    test_scenario::return_shared(root);
    destroy(royalty);
    destroy(royalty_pool_stake::destroy(s));
    destroy(pool);
    destroy(parent);
    test_scenario::end(scenario);
}

// === View accessors ===

#[test]
fun view_accessors_track_registration_lifecycle() {
    let mut scenario = begin();
    let (id_a, id_b) = create_two_pools_same_currency(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let stake_id = object::id(&s);
    assert_eq!(s.value(), 100);
    assert!(!s.has_registration(id_a));
    let mut pool_a = take_pool(&scenario, id_a);
    assert_eq!(pool_a.cumulative_royalty_per_share(), 0);
    let root = take_root(&scenario);
    pool_a.register_stake(&mut s, &root);
    assert!(s.has_registration(id_a));
    assert!(!s.has_registration(id_b));
    assert_eq!(s.registration_debt_for_testing(id_a), 0);
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, id_a, 1_000);
    scenario.next_tx(ALICE);
    let mut pool_a = take_pool(&scenario, id_a);
    assert_eq!(pool_a.cumulative_royalty_per_share(), 10_000_000_000_000_000_000);
    assert_eq!(pool_a.pending_royalties(&s), 1_000);
    let royalty = pool_a.claim_royalties(&mut s);
    assert_eq!(royalty.value(), 1_000);
    assert_eq!(s.registration_debt_for_testing(id_a), 100 * pool_a.cumulative_royalty_per_share());
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool_a, &mut s, &root), 0);
    assert!(!s.has_registration(id_a));
    assert_eq!(object::id(&s), stake_id);
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    balance::destroy_for_testing(royalty);
    test_scenario::end(scenario);
}

#[test]
fun pool_and_stake_views_track_lifecycle() {
    let mut scenario = begin();
    let (id_a, id_b) = create_two_pools_same_currency(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    next_tx_at(&mut scenario, T0);
    let mut pool_a = take_pool(&scenario, id_a);
    let mut pool_b = take_pool(&scenario, id_b);
    let root = take_root(&scenario);
    assert_eq!(s.pool_ids(), vector[]);
    assert_eq!(pool_a.balance_value(), 0);
    assert_eq!(pool_a.cumulative_royalty_per_share(), 0);
    assert_eq!(pool_a.last_settled_at_ms(), 0);
    pool_a.register_stake(&mut s, &root);
    assert_eq!(s.pool_ids(), vector[id_a]);
    assert_eq!(pool_a.last_settled_at_ms(), T0);
    pool_b.register_stake(&mut s, &root);
    assert_eq!(s.pool_ids(), vector[id_a, id_b]);
    pool_a.deposit(balance::create_for_testing<TEST_CURRENCY>(1_000));
    assert_eq!(pool_a.balance_value(), 1_000);
    assert_eq!(pool_a.cumulative_royalty_per_share(), 10_000_000_000_000_000_000);
    assert_eq!(pool_a.last_settled_at_ms(), T0);
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(pool_b);
    test_scenario::return_shared(root);
    next_tx_at(&mut scenario, T0 + 5);
    let mut pool_a = take_pool(&scenario, id_a);
    let mut pool_b = take_pool(&scenario, id_b);
    let root = take_root(&scenario);
    assert_eq!(pool_a.settle(&root), 0);
    assert_eq!(pool_a.last_settled_at_ms(), T0 + 5);
    assert_eq!(pool_a.balance_value(), 1_000);
    let royalty = pool_a.claim_royalties(&mut s);
    assert_eq!(royalty.value(), 1_000);
    assert_eq!(pool_a.balance_value(), 0);
    assert_eq!(pool_a.cumulative_royalty_per_share(), 10_000_000_000_000_000_000);
    assert_eq!(pool_a.last_settled_at_ms(), T0 + 5);
    unregister(&mut pool_a, &mut s, &root);
    assert_eq!(s.pool_ids(), vector[id_b]);
    unregister(&mut pool_b, &mut s, &root);
    assert_eq!(s.pool_ids(), vector[]);
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(pool_b);
    test_scenario::return_shared(root);
    balance::destroy_for_testing(royalty);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

#[test]
fun pending_royalties_is_zero_at_wrong_pool() {
    let mut scenario = begin();
    let (id_a, id_b) = create_two_pools_same_currency(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool_a = take_pool(&scenario, id_a);
    let root = take_root(&scenario);
    pool_a.register_stake(&mut s, &root);
    pool_a.deposit(balance::create_for_testing<TEST_CURRENCY>(500));
    let pool_b = take_pool(&scenario, id_b);
    assert_eq!(pool_a.pending_royalties(&s), 500);
    assert_eq!(pool_b.pending_royalties(&s), 0);
    destroy(pool_a.claim_royalties(&mut s));
    assert_eq!(unregister(&mut pool_a, &mut s, &root), 0);
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(pool_b);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

// === Cross-pool, same Currency ===

fun create_two_pools_same_currency(scenario: &mut Scenario): (ID, ID) {
    scenario.next_tx(ALICE);
    let mut parent_a = object::new(scenario.ctx());
    let mut parent_b = object::new(scenario.ctx());
    let issuance = scenario.take_immutable<Issuance>();
    let pool_a = royalty_pool::new_for_testing<TEST_CURRENCY>(&mut parent_a, &issuance);
    let pool_b = royalty_pool::new_for_testing<TEST_CURRENCY>(&mut parent_b, &issuance);
    test_scenario::return_immutable(issuance);
    let id_a = object::id(&pool_a);
    let id_b = object::id(&pool_b);
    pool_a.share();
    pool_b.share();
    destroy(parent_a);
    destroy(parent_b);
    (id_a, id_b)
}

#[test]
fun registrations_at_two_pools_same_currency_are_independent() {
    let mut scenario = begin();
    let (id_a, id_b) = create_two_pools_same_currency(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool_a = take_pool(&scenario, id_a);
    let root = take_root(&scenario);
    pool_a.register_stake(&mut s, &root);
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, id_a, 500);
    scenario.next_tx(ALICE);
    let mut pool_b = take_pool(&scenario, id_b);
    let root = take_root(&scenario);
    pool_b.register_stake(&mut s, &root);
    assert!(s.has_registration(id_a));
    assert!(s.has_registration(id_b));
    assert_eq!(s.registration_debt_for_testing(id_b), 0);
    test_scenario::return_shared(pool_b);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, id_b, 300);
    scenario.next_tx(ALICE);
    let mut pool_a = take_pool(&scenario, id_a);
    let mut pool_b = take_pool(&scenario, id_b);
    assert_eq!(pool_a.pending_royalties(&s), 500);
    assert_eq!(pool_b.pending_royalties(&s), 300);
    let r_a = pool_a.claim_royalties(&mut s);
    assert_eq!(pool_b.pending_royalties(&s), 300);
    let r_b = pool_b.claim_royalties(&mut s);
    assert_eq!(r_a.value(), 500);
    assert_eq!(r_b.value(), 300);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool_a, &mut s, &root), 0);
    assert!(!s.has_registration(id_a));
    assert!(s.has_registration(id_b));
    assert_eq!(pool_b.staked_shares(), 100);
    assert_eq!(unregister(&mut pool_b, &mut s, &root), 0);
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(pool_b);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    balance::destroy_for_testing(r_a);
    balance::destroy_for_testing(r_b);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_pool::ERegistrationNotFound)]
fun claim_aborts_at_wrong_pool() {
    let mut scenario = begin();
    let (id_a, id_b) = create_two_pools_same_currency(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool_a = take_pool(&scenario, id_a);
    let root = take_root(&scenario);
    pool_a.register_stake(&mut s, &root);
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(root);
    send_to_pool<TEST_CURRENCY>(&mut scenario, id_a, 500);
    scenario.next_tx(ALICE);
    let mut pool_b = take_pool(&scenario, id_b);
    let r = pool_b.claim_royalties(&mut s);
    balance::destroy_for_testing(r);
    test_scenario::return_shared(pool_b);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}

// === Event payloads ===

fun assert_created_payload(
    event: &RoyaltyPoolCreatedEvent<TEST_CURRENCY>,
    pool_id: ID,
    parent_id: ID,
    issuance_id: ID,
) {
    let (
        event_pool_id,
        event_work_id,
        event_issuance_id,
    ) = royalty_pool::royalty_pool_created_fields_for_testing(event);
    assert_eq!(event_pool_id, pool_id);
    assert_eq!(event_work_id, parent_id);
    assert_eq!(event_issuance_id, issuance_id);
}

fun assert_stake_created_payload(
    event: &RoyaltyPoolStakeCreatedEvent,
    stake_id: ID,
    issuance_id: ID,
) {
    let (
        event_stake_id,
        event_issuance_id,
        shares,
    ) = royalty_pool_stake::royalty_pool_stake_created_fields_for_testing(event);
    assert_eq!(event_stake_id, stake_id);
    assert_eq!(event_issuance_id, issuance_id);
    assert_eq!(shares, 100);
}

fun assert_registered_payload(
    event: &RoyaltyPoolStakeRegisteredEvent<TEST_CURRENCY>,
    pool_id: ID,
    stake_id: ID,
) {
    let (
        event_pool_id,
        event_stake_id,
        shares,
        staked_shares,
    ) = royalty_pool::royalty_pool_stake_registered_fields_for_testing(event);
    assert_eq!(event_pool_id, pool_id);
    assert_eq!(event_stake_id, stake_id);
    assert_eq!(shares, 100);
    assert_eq!(staked_shares, 100);
}

#[test]
fun full_lifecycle_emits_expected_events_with_exact_payloads() {
    let mut scenario = begin();
    let mut parent = object::new(scenario.ctx());
    let parent_id = parent.to_inner();
    let pool = new_pool<TEST_CURRENCY>(&scenario, &mut parent);
    let pool_id = object::id(&pool);
    let issuance_id = pool.issuance_id();
    let created = event::events_by_type<RoyaltyPoolCreatedEvent<TEST_CURRENCY>>();
    assert_eq!(created.length(), 1);
    assert_created_payload(&created[0], pool_id, parent_id, issuance_id);
    pool.share();
    destroy(parent);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let stake_id = object::id(&s);
    let stake_created = event::events_by_type<RoyaltyPoolStakeCreatedEvent>();
    assert_eq!(stake_created.length(), 1);
    assert_stake_created_payload(&stake_created[0], stake_id, issuance_id);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    let registered = event::events_by_type<RoyaltyPoolStakeRegisteredEvent<TEST_CURRENCY>>();
    assert_eq!(registered.length(), 1);
    assert_registered_payload(&registered[0], pool_id, stake_id);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(1_000));
    let deposited = event::events_by_type<RoyaltyDepositedEvent<TEST_CURRENCY>>();
    assert_eq!(deposited.length(), 1);
    let (
        d_pool_id,
        d_value,
        d_balance,
        d_index,
    ) = royalty_pool::royalty_deposited_fields_for_testing(
        &deposited[0],
    );
    assert_eq!(d_pool_id, pool_id);
    assert_eq!(d_value, 1_000);
    assert_eq!(d_balance, 1_000);
    assert_eq!(d_index, 10_000_000_000_000_000_000);
    test_scenario::return_shared(pool);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let royalty = pool.claim_royalties(&mut s);
    let claimed = event::events_by_type<RoyaltyClaimedEvent<TEST_CURRENCY>>();
    assert_eq!(claimed.length(), 1);
    let (
        c_pool_id,
        c_stake_id,
        c_value,
        c_balance,
    ) = royalty_pool::royalty_claimed_fields_for_testing(
        &claimed[0],
    );
    assert_eq!(c_pool_id, pool_id);
    assert_eq!(c_stake_id, stake_id);
    assert_eq!(c_value, 1_000);
    assert_eq!(c_balance, 0);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    let unregistered = event::events_by_type<RoyaltyPoolStakeUnregisteredEvent<TEST_CURRENCY>>();
    assert_eq!(unregistered.length(), 1);
    let (
        u_pool_id,
        u_stake_id,
        u_shares,
        u_value,
        u_balance,
        u_staked_shares,
    ) = royalty_pool::royalty_pool_stake_unregistered_fields_for_testing(&unregistered[0]);
    assert_eq!(u_pool_id, pool_id);
    assert_eq!(u_stake_id, stake_id);
    assert_eq!(u_shares, 100);
    assert_eq!(u_value, 0);
    assert_eq!(u_balance, 0);
    assert_eq!(u_staked_shares, 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    scenario.next_tx(ALICE);
    let recovered = royalty_pool_stake::destroy(s);
    let destroyed = event::events_by_type<RoyaltyPoolStakeDestroyedEvent>();
    assert_eq!(destroyed.length(), 1);
    let (
        x_stake_id,
        x_issuance_id,
        x_shares,
    ) = royalty_pool_stake::royalty_pool_stake_destroyed_fields_for_testing(&destroyed[0]);
    assert_eq!(x_stake_id, stake_id);
    assert_eq!(x_issuance_id, issuance_id);
    assert_eq!(x_shares, 100);
    destroy(recovered);
    balance::destroy_for_testing(royalty);
    test_scenario::end(scenario);
}

// === Permissionless funding, proven by sender ===

#[test]
fun stranger_funds_pool_without_capability() {
    let mut scenario = begin();
    let pool_id = create_pool(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool = take_pool(&scenario, pool_id);
    let root = take_root(&scenario);
    pool.register_stake(&mut s, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    scenario.next_tx(STRANGER);
    let mut pool = take_pool(&scenario, pool_id);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(300));
    test_scenario::return_shared(pool);
    scenario.next_tx(ALICE);
    let coin = coin::from_balance(balance::create_for_testing<TEST_CURRENCY>(500), scenario.ctx());
    let coin_id = object::id(&coin);
    transfer::public_transfer(coin, pool_id.to_address());
    scenario.next_tx(STRANGER);
    let mut pool = take_pool(&scenario, pool_id);
    let ticket = test_scenario::receiving_ticket_by_id<Coin<TEST_CURRENCY>>(coin_id);
    let recovered_value = pool.receive_coins(vector[ticket]);
    assert_eq!(recovered_value, 500);
    assert_eq!(pool.balance_value(), 300);
    test_scenario::return_shared(pool);
    scenario.next_tx(ALICE);
    let mut pool = take_pool(&scenario, pool_id);
    let royalty = pool.claim_royalties(&mut s);
    assert_eq!(royalty.value(), 300);
    assert_eq!(pool.balance_value(), 0);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    balance::destroy_for_testing(royalty);
    test_scenario::end(scenario);
}

#[test, expected_failure(abort_code = royalty_pool::ERegistrationNotFound)]
fun unregister_aborts_at_wrong_pool() {
    let mut scenario = begin();
    let (id_a, id_b) = create_two_pools_same_currency(&mut scenario);
    scenario.next_tx(ALICE);
    let mut s = new_stake(&mut scenario, 100);
    let mut pool_a = take_pool(&scenario, id_a);
    let root = take_root(&scenario);
    pool_a.register_stake(&mut s, &root);
    test_scenario::return_shared(pool_a);
    test_scenario::return_shared(root);
    scenario.next_tx(ALICE);
    let mut pool_b = take_pool(&scenario, id_b);
    let root = take_root(&scenario);
    assert_eq!(unregister(&mut pool_b, &mut s, &root), 0);
    test_scenario::return_shared(pool_b);
    test_scenario::return_shared(root);
    destroy(royalty_pool_stake::destroy(s));
    test_scenario::end(scenario);
}
