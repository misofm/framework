// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module record_delivery::delivery_tests;

use std::unit_test::{assert_eq, destroy};
use sui::{balance, event, test_scenario as ts};
use bps::bps;
use miso_music::{recording::{Self, Recording, RecordingAdminCap}, release::{Self, Release}};
use record::{pressing::{Self, Pressing, PressingAdminCap}, record::{Self, Record}};
use record_sale::{sale, witness::Witness as SaleWitness};
use release_license::release_license::{Self, ReleaseLicense, ReleaseRevenueForwardedEvent};
use record_delivery::delivery::{Self, Witness, RecordDeliveredEvent};

// === Structs ===

public struct USD() has drop;
public struct FutureIssuanceMethod() has drop;

// === Private Functions ===

fun setup(
    ctx: &mut TxContext, max_supply: u32, complete: bool,
): (Release, ReleaseLicense, Pressing, PressingAdminCap) {
    let (mut first, first_cap) = recording::new_for_testing(object::id_from_address(@0xF1), ctx);
    let (mut second, second_cap) = recording::new_for_testing(object::id_from_address(@0xF2), ctx);
    let (mut release, release_cap) = release::new(
        vector[release::new_release_track(&first), release::new_release_track(&second)], ctx,
    );
    let splits = vector[bps::new(6000), bps::new(4000)];
    let mut license = release_license::new(&mut release, &release_cap, splits);
    license.authorize(&mut first, &first_cap, &release, splits);
    if (complete) license.authorize(&mut second, &second_cap, &release, splits);
    assert_eq!(license.is_authorized(), complete);
    let (pressing, cap) = pressing::new(&mut release, &release_cap, 1, max_supply);
    destroy(first);
    destroy(first_cap);
    destroy(second);
    destroy(second_cap);
    destroy(release_cap);
    (release, license, pressing, cap)
}

#[test]
fun twenty_five_deliveries_then_one_paid_sale() {
    let mut scenario = ts::begin(@0xA);
    let (release, license, mut p, cap) = setup(scenario.ctx(), 1000, true);
    p.authorize_issuance<Witness>(&cap);
    let recipients = vector[
        @0xB, @0xB, @0xB, @0xB, @0xB,
        @0x101, @0x102, @0x103, @0x104, @0x105,
        @0x106, @0x107, @0x108, @0x109, @0x110,
        @0x111, @0x112, @0x113, @0x114, @0x115,
        @0x116, @0x117, @0x118, @0x119, @0x120,
    ];
    recipients.do!(|recipient| delivery::deliver(&mut p, &cap, &license, recipient));
    assert_eq!(p.supply(), 25);
    let deliveries = event::events_by_type<RecordDeliveredEvent>();
    assert_eq!(deliveries.length(), 25);
    assert_eq!(event::events_by_type<record::RecordCreatedEvent<Witness>>().length(), 25);
    assert!(event::events_by_type<sale::RecordSoldEvent<USD>>().is_empty());
    assert!(event::events_by_type<ReleaseRevenueForwardedEvent<USD>>().is_empty());
    p.revoke_issuance<Witness>(&cap);
    sale::authorize<USD>(&mut p, &cap, 100, 0);
    assert!(!p.is_issuance_authorized<Witness>());
    let payment = balance::create_for_testing<USD>(100);
    let sold = sale::purchase(&mut p, &release, &license, payment);
    assert_eq!(sold.number(), 26);
    assert_eq!(p.max_supply() - p.supply(), 974);
    assert_eq!(event::events_by_type<sale::RecordSoldEvent<USD>>().length(), 1);
    let paid = event::events_by_type<ReleaseRevenueForwardedEvent<USD>>();
    assert_eq!(paid.length(), 1);
    let (_, _, amounts, _) =
        release_license::release_revenue_forwarded_fields_for_testing(&paid[0]);
    assert_eq!(amounts, vector[60, 40]);
    let ids = vector::tabulate!(25, |i| {
        object::id_from_address(record::derive_address(&p, (i as u32) + 1))
    });
    let mut j = 0;
    while (j < deliveries.length()) {
        let (pressing_id, record_id, recipient) = delivery::delivered_fields_for_testing(
            &deliveries[j],
        );
        assert_eq!(pressing_id, object::id(&p));
        assert_eq!(record_id, ids[j]);
        assert_eq!(recipient, recipients[j]);
        j = j + 1;
    };
    sold.destroy();
    destroy(p);
    destroy(cap);
    destroy(release);
    destroy(license);
    let mut i = 0;
    while (i < 25) {
        scenario.next_tx(recipients[i]);
        let received = scenario.take_from_sender_by_id<Record>(ids[i]);
        assert_eq!(received.number(), (i as u32) + 1);
        received.destroy();
        i = i + 1;
    };
    scenario.end();
}

#[test]
fun both_issuance_methods_can_coexist_and_revoking_one_leaves_sales_open() {
    let mut ctx = tx_context::dummy();
    let (r, l, mut p, c) = setup(&mut ctx, 4, true);
    sale::authorize<USD>(&mut p, &c, 100, 0);
    p.authorize_issuance<Witness>(&c);
    delivery::deliver(&mut p, &c, &l, @0xB);
    p.revoke_issuance<Witness>(&c);
    assert!(p.is_issuance_authorized<SaleWitness>());
    let payment = balance::create_for_testing<USD>(100);
    let sold = sale::purchase(&mut p, &r, &l, payment);
    assert_eq!(sold.number(), 2);
    sold.destroy();
    destroy(r);
    destroy(l);
    destroy(p);
    destroy(c);
}

#[test, expected_failure(abort_code = record::ELicenseNotAuthorized)]
fun custom_issuance_method_cannot_mint_with_one_recording_missing() {
    let mut ctx = tx_context::dummy();
    let (_r, l, mut p, c) = setup(&mut ctx, 1, false);
    p.authorize_issuance<FutureIssuanceMethod>(&c);
    record::new(&mut p, &l, FutureIssuanceMethod()).destroy();
    abort
}

#[test, expected_failure(abort_code = record::EWrongReleaseLicense)]
fun foreign_license_cannot_mint() {
    let mut ctx = tx_context::dummy();
    let (_r, _l, mut p, c) = setup(&mut ctx, 1, true);
    let (_rr, other, _pp, _cc) = setup(&mut ctx, 1, true);
    p.authorize_issuance<Witness>(&c);
    delivery::deliver(&mut p, &c, &other, @0xB);
    abort
}

#[test, expected_failure(abort_code = delivery::EWrongPressingCap)]
fun foreign_cap_cannot_deliver() {
    let mut ctx = tx_context::dummy();
    let (_r, l, mut p, c) = setup(&mut ctx, 1, true);
    let (_rr, _ll, _pp, other) = setup(&mut ctx, 1, true);
    p.authorize_issuance<Witness>(&c);
    delivery::deliver(&mut p, &other, &l, @0xB);
    abort
}

#[test, expected_failure(abort_code = pressing::EIssuanceNotAuthorized)]
fun revoked_delivery_cannot_mint() {
    let mut ctx = tx_context::dummy();
    let (_r, l, mut p, c) = setup(&mut ctx, 1, true);
    p.authorize_issuance<Witness>(&c);
    p.revoke_issuance<Witness>(&c);
    delivery::deliver(&mut p, &c, &l, @0xB);
    abort
}

#[test, expected_failure(abort_code = pressing::EMaxSupplyReached)]
fun changing_issuance_methods_cannot_bypass_supply() {
    let mut ctx = tx_context::dummy();
    let (_r, l, mut p, c) = setup(&mut ctx, 1, true);
    p.authorize_issuance<FutureIssuanceMethod>(&c);
    record::new(&mut p, &l, FutureIssuanceMethod()).destroy();
    p.authorize_issuance<Witness>(&c);
    delivery::deliver(&mut p, &c, &l, @0xB);
    abort
}

#[test, expected_failure(abort_code = pressing::EUnauthorized)]
fun foreign_cap_cannot_add_a_issuance_method() {
    let mut ctx = tx_context::dummy();
    let (_r, _l, mut p, _c) = setup(&mut ctx, 1, true);
    let (_rr, _ll, _pp, other) = setup(&mut ctx, 1, true);
    p.authorize_issuance<Witness>(&other);
    abort
}

#[test, expected_failure(abort_code = release_license::ESplitsLocked)]
fun delegating_distribution_does_not_unlock_the_splits() {
    let mut ctx = tx_context::dummy();
    let (mut a, ca) = recording::new_for_testing(object::id_from_address(@0xF1), &mut ctx);
    let (mut b, cb) = recording::new_for_testing(object::id_from_address(@0xF2), &mut ctx);
    let (mut r, rc) = release::new(
        vector[release::new_release_track(&a), release::new_release_track(&b)], &mut ctx,
    );
    let splits = vector[bps::new(6000), bps::new(4000)];
    let mut l = release_license::new(&mut r, &rc, splits);
    l.authorize(&mut a, &ca, &r, splits);
    l.authorize(&mut b, &cb, &r, splits);
    let (mut p, c) = pressing::new(&mut r, &rc, 1, 10);
    p.authorize_issuance<Witness>(&c);
    l.set_splits(&rc, vector[bps::new(5000), bps::new(5000)]);
    abort
}

#[test, expected_failure(abort_code = pressing::EIssuanceNotAuthorized)]
fun sale_authority_does_not_allow_deliveries() {
    let mut ctx = tx_context::dummy();
    let (_release, license, mut pressing, cap) = setup(&mut ctx, 10, true);
    sale::authorize<USD>(&mut pressing, &cap, 100, 0);
    delivery::deliver(&mut pressing, &cap, &license, @0xB);
    abort
}

#[test]
fun zero_price_purchase_is_still_a_sale() {
    let mut ctx = tx_context::dummy();
    let (r, l, mut p, c) = setup(&mut ctx, 2, true);
    sale::authorize<USD>(&mut p, &c, 0, 0);
    p.authorize_issuance<Witness>(&c);
    let sold = sale::purchase(&mut p, &r, &l, balance::zero<USD>());
    delivery::deliver(&mut p, &c, &l, @0xB);
    assert_eq!(event::events_by_type<sale::RecordSoldEvent<USD>>().length(), 1);
    assert_eq!(event::events_by_type<RecordDeliveredEvent>().length(), 1);
    assert!(event::events_by_type<ReleaseRevenueForwardedEvent<USD>>().is_empty());
    assert_eq!(p.supply(), 2);
    sold.destroy();
    destroy(r);
    destroy(l);
    destroy(p);
    destroy(c);
}

#[test]
fun each_recording_approves_once_then_a_separate_pressing_admin_mints_twice() {
    let mut s = ts::begin(@0xA);
    let (first, first_cap) = recording::new_for_testing(object::id_from_address(@0xF1), s.ctx());
    let (second, second_cap) = recording::new_for_testing(object::id_from_address(@0xF2), s.ctx());
    let (mut release, cap) = release::new(
        vector[release::new_release_track(&first), release::new_release_track(&second)], s.ctx(),
    );
    let splits = vector[bps::new(6000), bps::new(4000)];
    let license = release_license::new(&mut release, &cap, splits);
    let (pressing, pressing_cap) = pressing::new(&mut release, &cap, 1, 2);
    first.share();
    second.share();
    release.share();
    license.share();
    pressing.share();
    transfer::public_transfer(first_cap, @0xB);
    transfer::public_transfer(second_cap, @0xC);
    transfer::public_transfer(cap, @0xA);
    transfer::public_transfer(pressing_cap, @0xD);

    vector[@0xB, @0xC].do!(|owner| {
        s.next_tx(owner);
        let recording_cap = s.take_from_sender<RecordingAdminCap>();
        let id = recording_cap.recording_admin_cap_recording_id();
        let mut recording = s.take_shared_by_id<Recording>(id);
        let release = s.take_shared<Release>();
        let mut license = s.take_shared<ReleaseLicense>();
        license.authorize(&mut recording, &recording_cap, &release, splits);
        assert_eq!(license.is_authorized(), owner == @0xC);
        ts::return_shared(license);
        ts::return_shared(release);
        ts::return_shared(recording);
        s.return_to_sender(recording_cap);
    });

    s.next_tx(@0xD);
    let pressing_cap = s.take_from_sender<PressingAdminCap>();
    let mut pressing = s.take_shared<Pressing>();
    let license = s.take_shared<ReleaseLicense>();
    pressing.authorize_issuance<Witness>(&pressing_cap);
    delivery::deliver(&mut pressing, &pressing_cap, &license, @0xE);
    delivery::deliver(&mut pressing, &pressing_cap, &license, @0xF);
    assert_eq!(pressing.supply(), 2);
    assert_eq!(license.authorized_recording_count(), 2);
    ts::return_shared(license);
    ts::return_shared(pressing);
    s.return_to_sender(pressing_cap);
    s.next_tx(@0xE);
    let first_copy = s.take_from_sender<Record>();
    assert_eq!(first_copy.number(), 1);
    first_copy.destroy();
    s.next_tx(@0xF);
    let second_copy = s.take_from_sender<Record>();
    assert_eq!(second_copy.number(), 2);
    second_copy.destroy();
    s.end();
}
