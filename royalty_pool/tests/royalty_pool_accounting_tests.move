// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module royalty_pool::royalty_pool_accounting_tests;

use royalty_pool::{
    royalty_pool::{Self, RoyaltyPool, RoyaltyPoolStakeUnregisteredEvent},
    royalty_pool_stake::{Self, RoyaltyPoolStake}
};
use share::{issuance, share::Share};
use std::{u64, unit_test::{assert_eq, destroy}};
use sui::{accumulator::{Self, AccumulatorRoot}, balance, event, test_scenario::{Self, Scenario}};

const ALICE: address = @0xA1;
const P: u256 = 1_000_000_000_000_000_000;
const SUPPLY: u64 = 100_000_000_000_000;
const OPS: u64 = 250;
const MAX_LIVE: u64 = 12;

public struct TEST_CURRENCY() has drop;

public struct Model {
    pool_id: ID,
    reserve: Share,
    stakes: vector<RoyaltyPoolStake>,
    idx_reg: vector<u256>,
    paid: vector<u64>,
    staked_at_fold: u64,
    registered: u64,
    deposited: u64,
    paid_out: u64,
}

fun begin(): Scenario {
    let mut sc = test_scenario::begin(@0x0);
    accumulator::create_for_testing(sc.ctx());
    sc.next_tx(ALICE);
    sc
}

fun unregister<Currency>(
    pool: &mut RoyaltyPool<Currency>,
    s: &mut RoyaltyPoolStake,
    root: &AccumulatorRoot,
): u64 {
    balance::destroy_for_testing(pool.unregister_stake(s, root))
}

fun debt_of(s: &RoyaltyPoolStake, pool_id: ID): u256 {
    s.registration_debt_for_testing(pool_id)
}

fun check(m: &Model, pool: &RoyaltyPool<TEST_CURRENCY>) {
    let idx = pool.cumulative_royalty_per_share();
    let mut owed: u256 = 0;
    let mut i = 0u64;
    while (i < m.stakes.length()) {
        let s = &m.stakes[i];
        let shares = s.value() as u256;
        let pend = pool.pending_royalties(s) as u256;
        let raw = shares * idx - debt_of(s, m.pool_id);
        assert_eq!((m.paid[i] as u256) + pend, shares * (idx - m.idx_reg[i]) / P);
        assert!(raw - pend * P < P, 100);
        owed = owed + raw;
        i = i + 1;
    };
    let scaled_balance = (pool.balance_value() as u256) * P;
    assert_eq!(scaled_balance, owed + (pool.remainder_for_testing() as u256));
    assert_eq!(pool.balance_value(), m.deposited - m.paid_out);
}

fun op_deposit(sc: &mut Scenario, m: &mut Model, v: u64) {
    sc.next_tx(ALICE);
    let mut pool = sc.take_shared_by_id<RoyaltyPool<TEST_CURRENCY>>(m.pool_id);
    let index = pool.cumulative_royalty_per_share();
    let remainder = pool.remainder_for_testing();
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(v));
    if (v == 0) {
        assert_eq!(event::num_events(), 0);
        assert_eq!(pool.cumulative_royalty_per_share(), index);
        assert_eq!(pool.remainder_for_testing(), remainder);
    } else {
        m.staked_at_fold = pool.staked_shares();
        m.deposited = m.deposited + v;
        assert!((pool.remainder_for_testing() as u256) < (pool.staked_shares() as u256), 101);
    };
    check(m, &pool);
    test_scenario::return_shared(pool);
}

fun op_register(sc: &mut Scenario, m: &mut Model, shares: u64) {
    sc.next_tx(ALICE);
    let mut pool = sc.take_shared_by_id<RoyaltyPool<TEST_CURRENCY>>(m.pool_id);
    let mut s = royalty_pool_stake::new(m.reserve.split(shares), sc.ctx());
    let idx = pool.cumulative_royalty_per_share();
    let root = sc.take_shared<AccumulatorRoot>();
    pool.register_stake(&mut s, &root);
    test_scenario::return_shared(root);
    assert_eq!(pool.pending_royalties(&s), 0);
    m.stakes.push_back(s);
    m.idx_reg.push_back(idx);
    m.paid.push_back(0);
    m.registered = m.registered + shares;
    check(m, &pool);
    test_scenario::return_shared(pool);
}

fun claim_in(pool: &mut RoyaltyPool<TEST_CURRENCY>, m: &mut Model, i: u64): u64 {
    let expected = pool.pending_royalties(&m.stakes[i]);
    let royalty = pool.claim_royalties(&mut m.stakes[i]);
    let got = royalty.value();
    balance::destroy_for_testing(royalty);
    assert_eq!(got, expected);
    assert_eq!(pool.pending_royalties(&m.stakes[i]), 0);
    *&mut m.paid[i] = m.paid[i] + got;
    m.paid_out = m.paid_out + got;
    got
}

fun op_claim(sc: &mut Scenario, m: &mut Model, i: u64) {
    sc.next_tx(ALICE);
    let mut pool = sc.take_shared_by_id<RoyaltyPool<TEST_CURRENCY>>(m.pool_id);
    claim_in(&mut pool, m, i);
    check(m, &pool);
    test_scenario::return_shared(pool);
}

fun op_unregister(sc: &mut Scenario, m: &mut Model, i: u64) {
    sc.next_tx(ALICE);
    let mut pool = sc.take_shared_by_id<RoyaltyPool<TEST_CURRENCY>>(m.pool_id);
    let pending = pool.pending_royalties(&m.stakes[i]);
    if (pending % 2 == 1) { claim_in(&mut pool, m, i); };
    let mut s = m.stakes.swap_remove(i);
    let idx_reg = m.idx_reg.swap_remove(i);
    let paid = m.paid.swap_remove(i);
    let idx = pool.cumulative_royalty_per_share();
    let shares = s.value() as u256;
    let still = pool.pending_royalties(&s);
    let residue = shares * idx - debt_of(&s, m.pool_id) - (still as u256) * P;
    assert!(residue < P, 102);
    let root = sc.take_shared<AccumulatorRoot>();
    let remainder_before = pool.remainder_for_testing() as u256;
    let out = pool.unregister_stake(&mut s, &root);
    assert_eq!(pool.remainder_for_testing() as u256, remainder_before + residue);
    assert_eq!(out.value(), still);
    assert_eq!((paid + still) as u256, shares * (idx - idx_reg) / P);
    let unregistered = event::events_by_type<RoyaltyPoolStakeUnregisteredEvent<TEST_CURRENCY>>();
    let (
        _,
        _,
        event_shares,
        value,
        balance,
        staked_shares,
    ) = royalty_pool::royalty_pool_stake_unregistered_fields_for_testing(&unregistered[0]);
    assert_eq!(event_shares, s.value());
    assert_eq!(value, still);
    assert_eq!(balance, pool.balance_value());
    assert_eq!(staked_shares, pool.staked_shares());
    m.paid_out = m.paid_out + balance::destroy_for_testing(out);
    test_scenario::return_shared(root);
    m.registered = m.registered - s.value();
    m.reserve.join(royalty_pool_stake::destroy(s));
    check(m, &pool);
    test_scenario::return_shared(pool);
}

fun rnd(s: &mut u64): u64 {
    let mut x = *s;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    *s = x;
    x
}

fun fuzz(seed: u64) {
    let mut sc = begin();
    let (pool_id, reserve) = setup<TEST_CURRENCY>(&mut sc);
    let mut m = Model {
        pool_id,
        reserve,
        stakes: vector[],
        idx_reg: vector[],
        paid: vector[],
        staked_at_fold: 0,
        registered: 0,
        deposited: 0,
        paid_out: 0,
    };
    let mut s = seed;
    let mut i = 0u64;
    while (i < OPS) {
        let r = rnd(&mut s) % 100;
        if (r < 3) {
            op_deposit(&mut sc, &mut m, 0);
        } else if (r < 40) {
            if (m.registered > 0) {
                let k = rnd(&mut s) % 5;
                let v = if (k == 0) 1
                else if (k == 1) rnd(&mut s) % 100 + 1
                else if (k == 2) rnd(&mut s) % 1_000_000 + 1
                else if (k == 3) rnd(&mut s) % 1_000_000_000 + 1
                else rnd(&mut s) % 1_000_000_000_000 + 1;
                op_deposit(&mut sc, &mut m, v);
            }
        } else if (r < 60) {
            let room = SUPPLY - m.registered;
            if (room > 0 && m.stakes.length() < MAX_LIVE) {
                let k = rnd(&mut s) % 8;
                let want = if (k == 0) 1
                else if (k == 1) 3
                else if (k == 2) 7
                else if (k == 3) rnd(&mut s) % 1000 + 1
                else if (k == 4) rnd(&mut s) % 1_000_000_000 + 1
                else if (k == 5) rnd(&mut s) % 1_000_000_000_000 + 1
                else if (k == 6) room / 2 + 1
                else room;
                op_register(&mut sc, &mut m, want.min(room));
            }
        } else if (r < 85) {
            if (m.stakes.length() > 0) {
                let j = rnd(&mut s) % m.stakes.length();
                op_claim(&mut sc, &mut m, j);
            }
        } else if (m.stakes.length() > 0) {
            let j = rnd(&mut s) % m.stakes.length();
            op_unregister(&mut sc, &mut m, j);
        };
        i = i + 1;
    };
    while (m.stakes.length() > 0) {
        let j = m.stakes.length() - 1;
        op_unregister(&mut sc, &mut m, j);
    };
    sc.next_tx(ALICE);
    let pool = sc.take_shared_by_id<RoyaltyPool<TEST_CURRENCY>>(pool_id);
    assert_eq!((pool.balance_value() as u256) * P, (pool.remainder_for_testing() as u256));
    assert_eq!(pool.balance_value(), m.deposited - m.paid_out);
    assert_eq!(m.reserve.value(), SUPPLY);
    test_scenario::return_shared(pool);
    let Model { reserve, stakes, .. } = m;
    destroy(reserve);
    stakes.destroy_empty();
    sc.end();
}

#[test]
fun accounting_is_exact_seed_1() { fuzz(0x9E3779B97F4A7C15) }
#[test]
fun accounting_is_exact_seed_2() { fuzz(0xD1B54A32D192ED03) }
#[test]
fun accounting_is_exact_seed_3() { fuzz(0x2545F4914F6CDD1D) }

// === Targeted scenarios ===

fun setup<Currency>(sc: &mut Scenario): (ID, Share) {
    let mut parent = object::new(sc.ctx());
    let (issuance, reserve) = issuance::new(&mut parent, SUPPLY, 6);
    let pool = royalty_pool::new_for_testing<Currency>(&mut parent, &issuance);
    let id = object::id(&pool);
    pool.share();
    issuance.freeze();
    destroy(parent);
    (id, reserve)
}

#[test]
fun late_small_registrant_gets_exact_floor() {
    let mut sc = begin();
    let (id, mut reserve) = setup<TEST_CURRENCY>(&mut sc);
    sc.next_tx(ALICE);
    let mut pool = sc.take_shared_by_id<RoyaltyPool<TEST_CURRENCY>>(id);
    let root = sc.take_shared<AccumulatorRoot>();
    let mut b = royalty_pool_stake::new(reserve.split(10), sc.ctx());
    pool.register_stake(&mut b, &root);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(1));
    let mut a = royalty_pool_stake::new(reserve.split(1), sc.ctx());
    pool.register_stake(&mut a, &root);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(20));
    assert_eq!(pool.pending_royalties(&a), 1);
    assert_eq!(pool.pending_royalties(&b), 19);
    let ra = pool.claim_royalties(&mut a);
    let rb = pool.claim_royalties(&mut b);
    assert_eq!(ra.value(), 1);
    assert_eq!(rb.value(), 19);
    assert_eq!(pool.balance_value(), 1);
    assert_eq!(unregister(&mut pool, &mut a, &root), 0);
    assert_eq!(unregister(&mut pool, &mut b, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(ra);
    destroy(rb);
    destroy(a);
    destroy(b);
    destroy(reserve);
    sc.end();
}

#[test]
fun remainder_accumulates_with_bounded_share_supply() {
    let mut sc = begin();
    let (id, mut reserve) = setup<TEST_CURRENCY>(&mut sc);
    sc.next_tx(ALICE);
    let mut pool = sc.take_shared_by_id<RoyaltyPool<TEST_CURRENCY>>(id);
    let root = sc.take_shared<AccumulatorRoot>();
    let mut s = royalty_pool_stake::new(reserve.split(SUPPLY - 1), sc.ctx());
    pool.register_stake(&mut s, &root);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(1));
    assert_eq!(pool.cumulative_royalty_per_share(), 10_000);
    assert_eq!(pool.remainder_for_testing(), 10_000);
    assert_eq!(pool.pending_royalties(&s), 0);
    pool.deposit(balance::create_for_testing<TEST_CURRENCY>(1));
    assert_eq!(pool.pending_royalties(&s), 1);
    let royalty = pool.claim_royalties(&mut s);
    assert_eq!(royalty.value(), 1);
    assert_eq!(unregister(&mut pool, &mut s, &root), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(royalty);
    destroy(royalty_pool_stake::destroy(s));
    destroy(reserve);
    sc.end();
}

#[test]
fun whale_claim_cycles_stay_solvent() {
    let mut sc = begin();
    let (id, mut reserve) = setup<u64>(&mut sc);
    sc.next_tx(ALICE);
    let mut pool = sc.take_shared_by_id<RoyaltyPool<u64>>(id);
    let root = sc.take_shared<AccumulatorRoot>();
    let mut whale = royalty_pool_stake::new(reserve.split(SUPPLY - 99_999_000), sc.ctx());
    let mut dust = royalty_pool_stake::new(reserve.split(99_999_000), sc.ctx());
    pool.register_stake(&mut whale, &root);
    pool.register_stake(&mut dust, &root);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    let mut paid_whale = 0u64;
    let mut paid_dust = 0u64;
    let mut tx = 0u64;
    while (tx < 10) {
        sc.next_tx(ALICE);
        let mut pool = sc.take_shared_by_id<RoyaltyPool<u64>>(id);
        let mut i = 0u64;
        while (i < 100) {
            pool.deposit(balance::create_for_testing<u64>(1));
            let claimed = pool.claim_royalties(&mut whale);
            paid_whale = paid_whale + balance::destroy_for_testing(claimed);
            if (pool.pending_royalties(&dust) > 0) {
                let claimed = pool.claim_royalties(&mut dust);
                paid_dust = paid_dust + balance::destroy_for_testing(claimed);
            };
            i = i + 1;
        };
        let idx = pool.cumulative_royalty_per_share();
        assert_eq!(paid_whale as u256, ((SUPPLY - 99_999_000) as u256) * idx / P);
        let pending_dust = pool.pending_royalties(&dust) as u256;
        assert_eq!((paid_dust as u256) + pending_dust, (99_999_000u64 as u256) * idx / P);
        test_scenario::return_shared(pool);
        tx = tx + 1;
    };
    sc.next_tx(ALICE);
    let mut pool = sc.take_shared_by_id<RoyaltyPool<u64>>(id);
    let root = sc.take_shared<AccumulatorRoot>();
    destroy(pool.claim_royalties(&mut dust));
    assert_eq!(unregister(&mut pool, &mut dust, &root), 0);
    destroy(pool.claim_royalties(&mut whale));
    assert_eq!(unregister(&mut pool, &mut whale, &root), 0);
    assert!(pool.balance_value() <= 2, 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(whale);
    destroy(dust);
    destroy(reserve);
    sc.end();
}

#[test]
fun staggered_claims_preserve_a_two_to_three_split() {
    let mut sc = begin();
    let (id, mut reserve) = setup<TEST_CURRENCY>(&mut sc);
    sc.next_tx(ALICE);
    let mut pool = sc.take_shared_by_id<RoyaltyPool<TEST_CURRENCY>>(id);
    let root = sc.take_shared<AccumulatorRoot>();
    let mut a = royalty_pool_stake::new(reserve.split(2), sc.ctx());
    let mut b = royalty_pool_stake::new(reserve.split(3), sc.ctx());
    pool.register_stake(&mut a, &root);
    pool.register_stake(&mut b, &root);
    let mut paid = 0;
    10u64.do!(|i| {
        pool.deposit(balance::create_for_testing<TEST_CURRENCY>(1));
        paid = paid + pool.claim_royalties(&mut a).destroy_for_testing();
        assert_eq!(paid, (i + 1) * 2 / 5);
        assert_eq!(pool.pending_royalties(&b), (i + 1) * 3 / 5);
        assert_eq!(pool.balance_value() + paid, i + 1);
    });
    assert_eq!(unregister(&mut pool, &mut b, &root), 6);
    assert_eq!(unregister(&mut pool, &mut a, &root), 0);
    assert_eq!(pool.balance_value(), 0);
    test_scenario::return_shared(pool);
    test_scenario::return_shared(root);
    destroy(a);
    destroy(b);
    destroy(reserve);
    sc.end();
}
