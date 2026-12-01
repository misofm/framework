// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module party_name::party_name_tests;

use miso_party::party;
use party_name::party_name::{Self, PartyNameClearedEvent, PartyNameSetEvent};
use std::{string::String, unit_test::{assert_eq, destroy}};
use sui::event::events_by_type;

fun ascii_name(len: u64): String {
    vector::tabulate!(len, |_| 97u8).to_string()
}

#[test]
fun set_and_read_name() {
    let ctx = &mut tx_context::dummy();
    let (mut p, cap) = party::new(ctx);
    assert!(!party_name::has_name(&p));
    party_name::set_name(&mut p, &cap, b"Test Artist".to_string());
    assert!(party_name::has_name(&p));
    assert_eq!(*party_name::name(&p), b"Test Artist".to_string());
    let events = events_by_type<PartyNameSetEvent>();
    assert_eq!(events.length(), 1);
    let (party_id, name) = party_name::party_name_set_fields_for_testing(&events[0]);
    assert_eq!(party_id, object::id(&p));
    assert_eq!(name, b"Test Artist".to_string());
    destroy(p);
    destroy(cap);
}

#[test]
fun replace_name_in_place_skips_equal_writes() {
    let ctx = &mut tx_context::dummy();
    let (mut p, cap) = party::new(ctx);
    party_name::set_name(&mut p, &cap, b"First".to_string());
    party_name::set_name(&mut p, &cap, b"First".to_string());
    party_name::set_name(&mut p, &cap, b"Second".to_string());
    assert_eq!(*party_name::name(&p), b"Second".to_string());
    assert_eq!(events_by_type<PartyNameSetEvent>().length(), 2);
    destroy(p);
    destroy(cap);
}

#[test]
fun clear_name_removes_once() {
    let ctx = &mut tx_context::dummy();
    let (mut p, cap) = party::new(ctx);
    party_name::set_name(&mut p, &cap, b"Test Artist".to_string());
    party_name::clear_name(&mut p, &cap);
    party_name::clear_name(&mut p, &cap);
    assert!(!party_name::has_name(&p));
    let events = events_by_type<PartyNameClearedEvent>();
    assert_eq!(events.length(), 1);
    assert_eq!(party_name::party_name_cleared_fields_for_testing(&events[0]), object::id(&p));
    destroy(p);
    destroy(cap);
}

#[test, expected_failure(abort_code = party_name::EEmptyName)]
fun set_empty_name_aborts() {
    let ctx = &mut tx_context::dummy();
    let (mut p, cap) = party::new(ctx);
    party_name::set_name(&mut p, &cap, b"".to_string());
    destroy(p);
    destroy(cap);
}

#[test, expected_failure(abort_code = party_name::ENoName)]
fun name_without_name_aborts() {
    let ctx = &mut tx_context::dummy();
    let (p, cap) = party::new(ctx);
    party_name::name(&p);
    destroy(p);
    destroy(cap);
}

#[test, expected_failure(abort_code = party::EUnauthorized)]
fun set_name_with_wrong_cap_aborts() {
    let ctx = &mut tx_context::dummy();
    let (mut p, cap) = party::new(ctx);
    let (other, other_cap) = party::new(ctx);
    party_name::set_name(&mut p, &other_cap, b"Hijacked".to_string());
    destroy(p);
    destroy(cap);
    destroy(other);
    destroy(other_cap);
}

#[test, expected_failure(abort_code = party::EUnauthorized)]
fun clear_name_with_wrong_cap_aborts() {
    let ctx = &mut tx_context::dummy();
    let (mut p, cap) = party::new(ctx);
    let (other, other_cap) = party::new(ctx);
    party_name::set_name(&mut p, &cap, b"Test Artist".to_string());
    party_name::clear_name(&mut p, &other_cap);
    destroy(p);
    destroy(cap);
    destroy(other);
    destroy(other_cap);
}

#[test]
fun set_name_at_max_length_succeeds() {
    let ctx = &mut tx_context::dummy();
    let (mut p, cap) = party::new(ctx);
    let max_name = ascii_name(200);
    party_name::set_name(&mut p, &cap, max_name);
    assert_eq!(*party_name::name(&p), max_name);
    destroy(p);
    destroy(cap);
}

#[test, expected_failure(abort_code = party_name::ENameTooLong)]
fun set_name_exceeding_max_length_aborts() {
    let ctx = &mut tx_context::dummy();
    let (mut p, cap) = party::new(ctx);
    party_name::set_name(&mut p, &cap, ascii_name(201));
    destroy(p);
    destroy(cap);
}
