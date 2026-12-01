// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module record_sale_allowance::record_sale_allowance_tests;

use bps::bps;
use miso_music::{recording, release::{Self, Release, ReleaseAdminCap}};
use record::{pressing::{Self, Pressing, PressingAdminCap}, record::Record};
use record_sale::{sale, witness::Witness as SaleWitness};
use record_sale_allowance::{record_sale_allowance, witness::Witness};
use release_license::release_license::{Self, ReleaseLicense, ReleaseRevenueForwardedEvent};
use std::{internal, string::String, type_name, unit_test::{assert_eq, destroy}};
use sui::{
    allowance::{Self, Allowance, AllowanceCap, RateLimit},
    balance::{Self, Balance},
    event,
    test_scenario::{Self as ts, Scenario}
};

public struct USD() has drop;

public struct OtherApp() has drop;

const FUNDER: address = @0xF;
const SPENDER: address = @0x5;
const RECIPIENT: address = @0xB;
const STRANGER: address = @0xE;
const FUNDS: u64 = 1_000;
const PRICE: u64 = 25;
const MS_PER_DAY: u64 = 86_400_000;

public struct Terms has drop {
    lifetime_cap: Option<u256>,
    start_ms: Option<u64>,
    expiry_ms: Option<u64>,
    rate_limit: Option<RateLimit>,
}

fun daily(limit: u64): Terms {
    Terms {
        lifetime_cap: option::none(),
        start_ms: option::none(),
        expiry_ms: option::none(),
        rate_limit: option::some(allowance::periodic_rate_limit(MS_PER_DAY, limit as u256)),
    }
}

fun name(): String {
    b"Card purchases".to_string()
}

fun setup(max_supply: u32): Scenario {
    let mut scenario = ts::begin(FUNDER);
    balance::create_for_testing<USD>(FUNDS).send_funds(FUNDER);
    share_sale(&mut scenario, max_supply);
    scenario.next_tx(FUNDER);
    scenario
}

fun share_sale(scenario: &mut Scenario, max_supply: u32) {
    let ctx = scenario.ctx();
    let (mut first, first_cap) = recording::new_for_testing(
        object::id_from_address(@0xF1),
        ctx,
    );
    let (mut second, second_cap) = recording::new_for_testing(
        object::id_from_address(@0xF2),
        ctx,
    );
    let (mut release, release_cap) = release::new_for_testing(
        vector[object::id(&first), object::id(&second)],
        ctx,
    );
    let mut license = release_license::new(
        &mut release,
        &release_cap,
        vector[bps::new(6_667), bps::new(3_333)],
    );
    license.approve_distributor<SaleWitness>(&release_cap);
    let splits = *license.splits();
    release_license::authorize(&mut license, &mut first, &first_cap, &release, splits);
    release_license::authorize(&mut license, &mut second, &second_cap, &release, splits);
    let (mut pressing, pressing_cap) = pressing::new(&mut release, &release_cap, 1, max_supply);
    sale::authorize<USD>(&mut pressing, &pressing_cap, &license, PRICE, 0);
    release.share();
    license.share();
    pressing.share();
    transfer::public_transfer(release_cap, FUNDER);
    transfer::public_transfer(pressing_cap, FUNDER);
    destroy(first);
    destroy(first_cap);
    destroy(second);
    destroy(second_cap);
}

fun issue(scenario: &mut Scenario, terms: Terms) {
    scenario.next_tx(FUNDER);
    let Terms { lifetime_cap, start_ms, expiry_ms, rate_limit } = terms;
    let proposal = allowance::propose_for_app<Balance<USD>, Witness>(
        name(),
        SPENDER,
        lifetime_cap,
        start_ms,
        expiry_ms,
        rate_limit,
        scenario.ctx(),
    );
    record_sale_allowance::issue(proposal, scenario.ctx());
}

fun buy(scenario: &mut Scenario, sender: address, amount: u64, reference: vector<u8>) {
    scenario.next_tx(sender);
    let mut allowance = scenario.take_shared<Allowance<Balance<USD>>>();
    let allowance_id = object::id(&allowance);
    spend_from(scenario, &mut allowance, allowance_id, FUNDER, amount, reference);
    ts::return_shared(allowance);
}

fun spend_from(
    scenario: &mut Scenario,
    allowance: &mut Allowance<Balance<USD>>,
    allowance_id: ID,
    funder: address,
    amount: u64,
    reference: vector<u8>,
) {
    let mut pressing = scenario.take_shared<Pressing>();
    let release = scenario.take_shared<Release>();
    let license = scenario.take_shared<ReleaseLicense>();
    let withdrawal = allowance::new_withdrawal_for_testing(
        allowance_id,
        ts::withdraw_balance_from_address<USD>(funder, amount),
    );
    record_sale_allowance::purchase(
        allowance,
        &mut pressing,
        &release,
        &license,
        withdrawal,
        RECIPIENT,
        reference,
        scenario.ctx(),
    );
    ts::return_shared(pressing);
    ts::return_shared(release);
    ts::return_shared(license);
}

fun finish(mut scenario: Scenario) {
    scenario.next_tx(FUNDER);
    destroy(scenario.take_from_sender<ReleaseAdminCap>());
    destroy(scenario.take_from_sender<PressingAdminCap>());
    scenario.end();
}

fun reference(length: u64): vector<u8> {
    vector::tabulate!(length, |i| i as u8)
}

// === Issue ===

#[test]
fun issue_binds_the_allowance_to_the_package_witness() {
    let mut scenario = setup(10);
    issue(&mut scenario, daily(100));
    scenario.next_tx(FUNDER);
    let allowance = scenario.take_shared<Allowance<Balance<USD>>>();
    let settings = allowance.settings();
    assert_eq!(settings.funder(), FUNDER);
    assert_eq!(settings.spender(), option::some(SPENDER));
    assert_eq!(settings.app(), option::some(type_name::with_defining_ids<Witness>()));
    assert_eq!(*settings.name(), name());
    assert_eq!(allowance.current_spend(), 0);
    let cap = scenario.take_from_sender<AllowanceCap<Balance<USD>>>();
    assert_eq!(cap.allowance(), object::id(&allowance));
    ts::return_to_sender(&scenario, cap);
    ts::return_shared(allowance);
    finish(scenario);
}

#[test, expected_failure(abort_code = allowance::EWrongApp)]
fun issue_of_a_proposal_for_another_app_aborts() {
    let mut scenario = setup(10);
    let proposal = allowance::propose_for_app<Balance<USD>, OtherApp>(
        name(),
        SPENDER,
        option::none(),
        option::none(),
        option::none(),
        option::some(allowance::periodic_rate_limit(MS_PER_DAY, 100)),
        scenario.ctx(),
    );
    record_sale_allowance::issue(proposal, scenario.ctx());
    abort
}

// === Purchase ===

#[test]
fun purchase_sends_the_record_to_the_recipient_and_pays_the_tracks() {
    let mut scenario = setup(10);
    issue(&mut scenario, daily(100));
    buy(&mut scenario, SPENDER, PRICE, b"order");
    let purchased = event::events_by_type<record_sale_allowance::RecordPurchasedEvent<USD>>();
    assert_eq!(purchased.length(), 1);
    let (
        allowance_id,
        record_id,
        pressing_id,
        recipient,
        price,
        event_reference,
    ) = record_sale_allowance::record_purchased_fields_for_testing(&purchased[0]);
    assert_eq!(recipient, RECIPIENT);
    assert_eq!(price, PRICE);
    assert_eq!(event_reference, b"order");
    let sold = event::events_by_type<sale::RecordSoldEvent<USD>>();
    let (sold_record_id, sold_pressing_id, sold_price) = sale::record_sold_fields_for_testing(
        &sold[0],
    );
    assert_eq!(sold_record_id, record_id);
    assert_eq!(sold_pressing_id, pressing_id);
    assert_eq!(sold_price, PRICE);
    let forwarded = event::events_by_type<ReleaseRevenueForwardedEvent<USD>>();
    let (_, _, values, remainder) = release_license::release_revenue_forwarded_fields_for_testing(
        &forwarded[0],
    );
    assert_eq!(values, vector[16, 8]);
    assert_eq!(remainder, 1);
    scenario.next_tx(RECIPIENT);
    let record = scenario.take_from_sender<Record>();
    assert_eq!(object::id(&record), record_id);
    assert_eq!(record.pressing_id(), pressing_id);
    assert_eq!(record.number(), 1);
    record.destroy();
    let allowance = scenario.take_shared<Allowance<Balance<USD>>>();
    assert_eq!(object::id(&allowance), allowance_id);
    assert_eq!(allowance.current_spend(), PRICE as u256);
    ts::return_shared(allowance);
    let pressing = scenario.take_shared<Pressing>();
    assert_eq!(pressing.supply(), 1);
    ts::return_shared(pressing);
    finish(scenario);
}

#[test]
fun purchases_up_to_the_rate_limit_each_send_a_record() {
    let mut scenario = setup(10);
    issue(&mut scenario, daily(2 * PRICE));
    buy(&mut scenario, SPENDER, PRICE, b"first");
    buy(&mut scenario, SPENDER, PRICE, b"second");
    scenario.next_tx(RECIPIENT);
    let allowance = scenario.take_shared<Allowance<Balance<USD>>>();
    assert_eq!(allowance.current_spend(), (2 * PRICE) as u256);
    assert_eq!(allowance.settings().rate_limit().borrow().spent(), (2 * PRICE) as u256);
    ts::return_shared(allowance);
    let pressing = scenario.take_shared<Pressing>();
    assert_eq!(pressing.supply(), 2);
    ts::return_shared(pressing);
    finish(scenario);
}

#[test]
fun purchase_in_a_later_window_spends_again() {
    let mut scenario = setup(10);
    issue(&mut scenario, daily(PRICE));
    buy(&mut scenario, SPENDER, PRICE, b"today");
    let builder = scenario.ctx_builder().set_clock_timestamp(MS_PER_DAY + 10);
    scenario.next_with_context(builder);
    buy(&mut scenario, SPENDER, PRICE, b"tomorrow");
    scenario.next_tx(RECIPIENT);
    let allowance = scenario.take_shared<Allowance<Balance<USD>>>();
    assert_eq!(allowance.current_spend(), (2 * PRICE) as u256);
    ts::return_shared(allowance);
    finish(scenario);
}

#[test]
fun purchase_accepts_an_empty_reference_and_one_of_the_maximum_length() {
    let mut scenario = setup(10);
    issue(&mut scenario, daily(100));
    buy(&mut scenario, SPENDER, PRICE, vector[]);
    buy(&mut scenario, SPENDER, PRICE, reference(32));
    let purchased = event::events_by_type<record_sale_allowance::RecordPurchasedEvent<USD>>();
    let (
        _,
        _,
        _,
        _,
        _,
        event_reference,
    ) = record_sale_allowance::record_purchased_fields_for_testing(
        &purchased[0],
    );
    assert_eq!(event_reference, reference(32));
    finish(scenario);
}

#[test, expected_failure(abort_code = record_sale_allowance::EReferenceTooLong)]
fun purchase_with_a_reference_longer_than_the_maximum_aborts() {
    let mut scenario = setup(10);
    issue(&mut scenario, daily(100));
    buy(&mut scenario, SPENDER, PRICE, reference(33));
    abort
}

#[test, expected_failure(abort_code = allowance::ENotSpender)]
fun purchase_by_another_sender_aborts() {
    let mut scenario = setup(10);
    issue(&mut scenario, daily(100));
    buy(&mut scenario, STRANGER, PRICE, b"order");
    abort
}

#[test, expected_failure(abort_code = allowance::EExceedsRateLimit)]
fun purchase_over_the_rate_limit_aborts() {
    let mut scenario = setup(10);
    issue(&mut scenario, daily(2 * PRICE));
    buy(&mut scenario, SPENDER, PRICE, b"first");
    buy(&mut scenario, SPENDER, PRICE, b"second");
    buy(&mut scenario, SPENDER, PRICE, b"third");
    abort
}

#[test, expected_failure(abort_code = allowance::EExceedsLifetimeCap)]
fun purchase_over_the_lifetime_cap_aborts() {
    let mut scenario = setup(10);
    issue(
        &mut scenario,
        Terms {
            lifetime_cap: option::some(PRICE as u256),
            start_ms: option::none(),
            expiry_ms: option::some(MS_PER_DAY),
            rate_limit: option::none(),
        },
    );
    buy(&mut scenario, SPENDER, PRICE, b"first");
    buy(&mut scenario, SPENDER, PRICE, b"second");
    abort
}

#[test, expected_failure(abort_code = allowance::EExpired)]
fun purchase_after_the_allowance_expires_aborts() {
    let mut scenario = setup(10);
    issue(
        &mut scenario,
        Terms {
            lifetime_cap: option::some(100),
            start_ms: option::none(),
            expiry_ms: option::some(MS_PER_DAY),
            rate_limit: option::none(),
        },
    );
    let builder = scenario.ctx_builder().set_clock_timestamp(MS_PER_DAY);
    scenario.next_with_context(builder);
    buy(&mut scenario, SPENDER, PRICE, b"late");
    abort
}

#[test, expected_failure(abort_code = allowance::ENotStarted)]
fun purchase_before_the_allowance_starts_aborts() {
    let mut scenario = setup(10);
    issue(
        &mut scenario,
        Terms {
            lifetime_cap: option::some(100),
            start_ms: option::some(MS_PER_DAY),
            expiry_ms: option::some(2 * MS_PER_DAY),
            rate_limit: option::none(),
        },
    );
    buy(&mut scenario, SPENDER, PRICE, b"early");
    abort
}

#[test, expected_failure(abort_code = allowance::EWrongApp)]
fun purchase_from_an_allowance_without_an_app_aborts() {
    let mut scenario = setup(10);
    allowance::new<Balance<USD>>(
        name(),
        SPENDER,
        option::none(),
        option::none(),
        option::none(),
        option::some(allowance::periodic_rate_limit(MS_PER_DAY, 100)),
        scenario.ctx(),
    );
    buy(&mut scenario, SPENDER, PRICE, b"order");
    abort
}

#[test, expected_failure(abort_code = allowance::EWrongApp)]
fun purchase_from_an_allowance_bound_to_another_app_aborts() {
    let mut scenario = setup(10);
    let proposal = allowance::propose_for_app<Balance<USD>, OtherApp>(
        name(),
        SPENDER,
        option::none(),
        option::none(),
        option::none(),
        option::some(allowance::periodic_rate_limit(MS_PER_DAY, 100)),
        scenario.ctx(),
    );
    allowance::issue(
        proposal,
        allowance::settings_permit(internal::permit<OtherApp>()),
        scenario.ctx(),
    );
    buy(&mut scenario, SPENDER, PRICE, b"order");
    abort
}

#[test, expected_failure(abort_code = allowance::EWrongAllowance)]
fun purchase_with_a_withdrawal_for_another_allowance_aborts() {
    let mut scenario = setup(10);
    issue(&mut scenario, daily(100));
    scenario.next_tx(SPENDER);
    let mut allowance = scenario.take_shared<Allowance<Balance<USD>>>();
    spend_from(
        &mut scenario,
        &mut allowance,
        object::id_from_address(@0xA11),
        FUNDER,
        PRICE,
        b"order",
    );
    abort
}

#[test, expected_failure(abort_code = allowance::EWrongFunder)]
fun purchase_with_a_withdrawal_from_another_address_aborts() {
    let mut scenario = setup(10);
    balance::create_for_testing<USD>(FUNDS).send_funds(STRANGER);
    issue(&mut scenario, daily(100));
    scenario.next_tx(SPENDER);
    let mut allowance = scenario.take_shared<Allowance<Balance<USD>>>();
    let allowance_id = object::id(&allowance);
    spend_from(&mut scenario, &mut allowance, allowance_id, STRANGER, PRICE, b"order");
    abort
}

#[test, expected_failure(abort_code = sale::EWrongPayment)]
fun purchase_with_less_than_the_price_aborts() {
    let mut scenario = setup(10);
    issue(&mut scenario, daily(100));
    buy(&mut scenario, SPENDER, PRICE - 1, b"order");
    abort
}

#[test, expected_failure(abort_code = sale::EWrongPayment)]
fun purchase_with_more_than_the_price_aborts() {
    let mut scenario = setup(10);
    issue(&mut scenario, daily(100));
    buy(&mut scenario, SPENDER, PRICE + 1, b"order");
    abort
}

#[test, expected_failure(abort_code = pressing::EMaxSupplyReached)]
fun purchase_of_a_sold_out_pressing_aborts() {
    let mut scenario = setup(1);
    issue(&mut scenario, daily(100));
    buy(&mut scenario, SPENDER, PRICE, b"first");
    buy(&mut scenario, SPENDER, PRICE, b"second");
    abort
}
