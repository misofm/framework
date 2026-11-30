// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module royalty_pool::royalty_pool_remainder_tests;

use royalty_pool::{royalty_pool::{Self, RoyaltyPool}, royalty_pool_stake::{Self, RoyaltyPoolStake}};
use share::{issuance, share::Share};
use std::unit_test::{assert_eq, destroy};
use sui::{accumulator::{Self, AccumulatorRoot}, balance, test_scenario::{Self, Scenario}};

const ALICE: address = @0xA1;
const P: u256 = 1_000_000_000_000_000_000;
const SUPPLY: u64 = 100_000_000_000_000;

public struct CURRENCY() has drop;

fun begin(): Scenario {
    let mut sc = test_scenario::begin(@0x0);
    accumulator::create_for_testing(sc.ctx());
    sc.next_tx(ALICE);
    sc
}

fun new_stake(sc: &mut Scenario, reserve: &mut Share, n: u64): RoyaltyPoolStake {
    royalty_pool_stake::new(reserve.split(n), sc.ctx())
}

fun fund(pool: &mut RoyaltyPool<CURRENCY>, v: u64) {
    pool.deposit(balance::create_for_testing<CURRENCY>(v));
}

fun scaled_owed(pool: &RoyaltyPool<CURRENCY>, s: &RoyaltyPoolStake): u256 {
    (s.value() as u256) * pool.cumulative_royalty_per_share()
        - s.registration_debt_for_testing(object::id(pool))
}

fun exit(
    pool: &mut RoyaltyPool<CURRENCY>,
    s: RoyaltyPoolStake,
    reserve: &mut Share,
    root: &AccumulatorRoot,
): u64 {
    let mut s = s;
    let out = pool.unregister_stake(&mut s, root);
    reserve.join(royalty_pool_stake::destroy(s));
    balance::destroy_for_testing(out)
}

#[test]
fun sole_staker_cycles_then_late_staker_collects() {
    let mut sc = begin();
    let root = sc.take_shared<AccumulatorRoot>();
    let mut parent = object::new(sc.ctx());
    let (issuance, mut reserve) = issuance::new(&mut parent, SUPPLY, 6);
    let mut pool = royalty_pool::new_for_testing<CURRENCY>(&mut parent, &issuance);
    let mut paid = 0u64;
    let mut i = 0u64;
    while (i < 100) {
        let mut s = new_stake(&mut sc, &mut reserve, SUPPLY - 1);
        pool.register_stake(&mut s, &root);
        fund(&mut pool, 1);
        paid = paid + exit(&mut pool, s, &mut reserve, &root);
        assert_eq!((pool.balance_value() as u256) * P, pool.remainder_for_testing() as u256);
        i = i + 1;
    };
    assert_eq!(paid, 99);
    assert_eq!(pool.balance_value(), 1);
    assert_eq!(pool.staked_shares(), 0);
    let mut late = new_stake(&mut sc, &mut reserve, SUPPLY);
    pool.register_stake(&mut late, &root);
    fund(&mut pool, 1_000_000);
    assert_eq!(exit(&mut pool, late, &mut reserve, &root), 1_000_001);
    assert_eq!(pool.balance_value(), 0);
    assert_eq!(pool.remainder_for_testing(), 0);
    destroy(reserve);
    destroy(issuance);
    destroy(pool);
    destroy(parent);
    test_scenario::return_shared(root);
    sc.end();
}

#[test]
fun realistic_remaining_staker_collects_residue() {
    let mut sc = begin();
    let root = sc.take_shared<AccumulatorRoot>();
    let mut parent = object::new(sc.ctx());
    let (issuance, mut reserve) = issuance::new(&mut parent, SUPPLY, 6);
    let mut pool = royalty_pool::new_for_testing<CURRENCY>(&mut parent, &issuance);
    let a_shares = 37_123_456_789_012;
    let mut a = new_stake(&mut sc, &mut reserve, a_shares);
    let mut b = new_stake(&mut sc, &mut reserve, SUPPLY - a_shares);
    pool.register_stake(&mut a, &root);
    pool.register_stake(&mut b, &root);
    let mut total = 0u64;
    let mut out = 0u64;
    vector[1_234_567u64, 25_000_000, 999_999, 987_654_321_123, 4_200_000_001].do!(|v| {
        fund(&mut pool, v);
        total = total + v;
        out = out + balance::destroy_for_testing(pool.claim_royalties(&mut a));
    });
    let ra = scaled_owed(&pool, &a) % P;
    out = out + exit(&mut pool, a, &mut reserve, &root);
    assert_eq!(pool.remainder_for_testing() as u256, ra);
    fund(&mut pool, 1);
    total = total + 1;
    out = out + exit(&mut pool, b, &mut reserve, &root);
    assert_eq!((pool.balance_value() as u256) * P, pool.remainder_for_testing() as u256);
    assert_eq!(out + pool.balance_value(), total);
    let mut late = new_stake(&mut sc, &mut reserve, SUPPLY);
    pool.register_stake(&mut late, &root);
    fund(&mut pool, 1_000);
    total = total + 1_000;
    out = out + exit(&mut pool, late, &mut reserve, &root);
    assert_eq!(out, total);
    assert_eq!(pool.balance_value(), 0);
    destroy(reserve);
    destroy(issuance);
    destroy(pool);
    destroy(parent);
    test_scenario::return_shared(root);
    sc.end();
}

#[test]
fun thirty_large_residues_between_folds() {
    let mut sc = begin();
    let root = sc.take_shared<AccumulatorRoot>();
    let mut parent = object::new(sc.ctx());
    let (issuance, mut reserve) = issuance::new(&mut parent, SUPPLY, 6);
    let mut pool = royalty_pool::new_for_testing<CURRENCY>(&mut parent, &issuance);
    let mut filler = new_stake(&mut sc, &mut reserve, 10_000_000_000_000);
    pool.register_stake(&mut filler, &root);
    let mut stakes = vector[];
    30u64.do!(|_| {
        let mut s = new_stake(&mut sc, &mut reserve, 3_000_000_000_000);
        pool.register_stake(&mut s, &root);
        stakes.push_back(s);
    });
    fund(&mut pool, 33);
    while (stakes.length() > 0) {
        let s = stakes.pop_back();
        assert_eq!(exit(&mut pool, s, &mut reserve, &root), 0);
    };
    stakes.destroy_empty();
    assert_eq!(pool.remainder_for_testing() as u256, 30 * 990_000_000_000_000_000);
    fund(&mut pool, 1);
    assert!((pool.remainder_for_testing() as u256) < (pool.staked_shares() as u256), 0);
    assert_eq!(exit(&mut pool, filler, &mut reserve, &root), 34);
    assert_eq!(pool.balance_value(), 0);
    destroy(reserve);
    destroy(issuance);
    destroy(pool);
    destroy(parent);
    test_scenario::return_shared(root);
    sc.end();
}

#[test]
fun last_stake_leaves_without_fold_then_new_cohort() {
    let mut sc = begin();
    let root = sc.take_shared<AccumulatorRoot>();
    let mut parent = object::new(sc.ctx());
    let (issuance, mut reserve) = issuance::new(&mut parent, SUPPLY, 6);
    let mut pool = royalty_pool::new_for_testing<CURRENCY>(&mut parent, &issuance);
    let mut a = new_stake(&mut sc, &mut reserve, 3);
    pool.register_stake(&mut a, &root);
    fund(&mut pool, 1);
    assert_eq!(exit(&mut pool, a, &mut reserve, &root), 0);
    assert_eq!(pool.remainder_for_testing() as u256, P);
    let mut b = new_stake(&mut sc, &mut reserve, 7);
    pool.register_stake(&mut b, &root);
    assert_eq!(pool.pending_royalties(&b), 0);
    assert_eq!(exit(&mut pool, b, &mut reserve, &root), 0);
    assert_eq!(pool.remainder_for_testing() as u256, P);
    let mut x = new_stake(&mut sc, &mut reserve, 1);
    let mut y = new_stake(&mut sc, &mut reserve, 2);
    pool.register_stake(&mut x, &root);
    pool.register_stake(&mut y, &root);
    fund(&mut pool, 2);
    let px = exit(&mut pool, x, &mut reserve, &root);
    let py = exit(&mut pool, y, &mut reserve, &root);
    assert_eq!(px, 1);
    assert_eq!(py, 2);
    assert_eq!(pool.balance_value(), 0);
    assert_eq!(pool.remainder_for_testing(), 0);
    destroy(reserve);
    destroy(issuance);
    destroy(pool);
    destroy(parent);
    test_scenario::return_shared(root);
    sc.end();
}
