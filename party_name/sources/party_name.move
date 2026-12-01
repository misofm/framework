// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module party_name::party_name;

use miso_party::party::{Party, PartyAdminCap};
use std::string::String;
use sui::{dynamic_field as df, event::emit};

// === Errors ===

const EEmptyName: u64 = 0;
const ENoName: u64 = 1;
const ENameTooLong: u64 = 2;

// === Constants ===

const MAX_NAME_LENGTH: u64 = 200;

// === Structs ===

public struct PartyNameKey() has copy, drop, store;

// === Events ===

public struct PartyNameSetEvent has copy, drop {
    party_id: ID,
    name: String,
}

public struct PartyNameClearedEvent has copy, drop {
    party_id: ID,
}

// === View Functions ===

public fun has_name(party: &Party): bool {
    df::exists(party.uid(), PartyNameKey())
}

public fun name(party: &Party): &String {
    assert!(has_name(party), ENoName);
    df::borrow(party.uid(), PartyNameKey())
}

// === Admin Functions ===

public fun set_name(party: &mut Party, cap: &PartyAdminCap, name: String) {
    assert!(!name.is_empty(), EEmptyName);
    assert!(name.length() <= MAX_NAME_LENGTH, ENameTooLong);
    let party_id = object::id(party);
    let uid = party.uid_mut(cap);
    if (df::exists(uid, PartyNameKey())) {
        let previous: &mut String = df::borrow_mut(uid, PartyNameKey());
        if (*previous == name) return;
        *previous = name;
    } else {
        df::add(uid, PartyNameKey(), name);
    };
    emit(PartyNameSetEvent { party_id, name });
}

public fun clear_name(party: &mut Party, cap: &PartyAdminCap) {
    let party_id = object::id(party);
    let uid = party.uid_mut(cap);
    if (!df::exists(uid, PartyNameKey())) return;
    let _: String = df::remove(uid, PartyNameKey());
    emit(PartyNameClearedEvent { party_id });
}

// === Test Functions ===

#[test_only]
public fun party_name_set_fields_for_testing(event: &PartyNameSetEvent): (ID, String) {
    (event.party_id, event.name)
}

#[test_only]
public fun party_name_cleared_fields_for_testing(event: &PartyNameClearedEvent): ID {
    event.party_id
}
