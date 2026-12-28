// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module record::pressing;

use miso_music::release::{Release, ReleaseAdminCap};
use std::type_name::{Self, TypeName};
use sui::{derived_object, event::emit, vec_set::{Self, VecSet}};

// === Errors ===

const EUnauthorized: u64 = 0;
const EZeroEdition: u64 = 1;
const EZeroMaxSupply: u64 = 2;
const EIssuanceNotAuthorized: u64 = 3;
const EMaxSupplyReached: u64 = 4;
const EPreviousEditionNotFound: u64 = 5;
const EIssuanceAlreadyAuthorized: u64 = 6;

// === Structs ===

public struct Pressing has key {
    id: UID,
    release_id: ID,
    edition: u16,
    supply: u32,
    max_supply: u32,
    issuance_methods: VecSet<TypeName>,
}

public struct PressingAdminCap has key, store {
    id: UID,
    pressing_id: ID,
}

public struct PressingKey(u16) has copy, drop, store;

public struct PressingAdminCapKey() has copy, drop, store;

// === Events ===

public struct PressingCreatedEvent has copy, drop {
    pressing_id: ID,
    pressing_admin_cap_id: ID,
    release_id: ID,
    edition: u16,
    max_supply: u32,
}

public struct PressingIssuanceAuthorizedEvent<phantom IssuanceMethod> has copy, drop {
    pressing_id: ID,
}

public struct PressingIssuanceRevokedEvent<phantom IssuanceMethod> has copy, drop {
    pressing_id: ID,
}

// === Method Aliases ===

public use fun pressing_admin_cap_pressing_id as PressingAdminCap.pressing_id;

// === Public Functions ===

public fun share(self: Pressing) {
    transfer::share_object(self);
}

// === View Functions ===

public fun release_id(self: &Pressing): ID {
    self.release_id
}

public fun edition(self: &Pressing): u16 {
    self.edition
}

public fun supply(self: &Pressing): u32 {
    self.supply
}

public fun max_supply(self: &Pressing): u32 {
    self.max_supply
}

public fun issuance_methods(self: &Pressing): &VecSet<TypeName> {
    &self.issuance_methods
}

public fun is_issuance_authorized<IssuanceMethod: drop>(self: &Pressing): bool {
    self.issuance_methods.contains(&type_name::with_defining_ids<IssuanceMethod>())
}

public fun derive_address(release: &Release, edition: u16): address {
    derived_object::derive_address(object::id(release), PressingKey(edition))
}

public fun uid(self: &Pressing): &UID {
    &self.id
}

public fun pressing_admin_cap_pressing_id(cap: &PressingAdminCap): ID {
    cap.pressing_id
}

public fun derive_admin_cap_address(self: &Pressing): address {
    derived_object::derive_address(self.id.to_inner(), PressingAdminCapKey())
}

// === Admin Functions ===

public fun new(
    release: &mut Release,
    release_cap: &ReleaseAdminCap,
    edition: u16,
    max_supply: u32,
): (Pressing, PressingAdminCap) {
    let release_uid = release.uid_mut(release_cap);
    assert!(edition > 0, EZeroEdition);
    assert!(max_supply > 0, EZeroMaxSupply);
    let release_id = release_uid.to_inner();
    assert!(
        edition == 1 || derived_object::exists(release_uid, PressingKey(edition - 1)),
        EPreviousEditionNotFound,
    );
    let mut id = derived_object::claim(release_uid, PressingKey(edition));
    let pressing_id = id.to_inner();
    let admin_cap = PressingAdminCap {
        id: derived_object::claim(&mut id, PressingAdminCapKey()),
        pressing_id,
    };
    emit(PressingCreatedEvent {
        pressing_id,
        pressing_admin_cap_id: object::id(&admin_cap),
        release_id,
        edition,
        max_supply,
    });
    let pressing = Pressing {
        id,
        release_id,
        edition,
        supply: 0,
        max_supply,
        issuance_methods: vec_set::empty(),
    };
    (pressing, admin_cap)
}

public fun authorize_issuance<IssuanceMethod: drop>(
    self: &mut Pressing,
    cap: &PressingAdminCap,
) {
    self.authorize(cap);
    let issuance_method = type_name::with_defining_ids<IssuanceMethod>();
    assert!(!self.issuance_methods.contains(&issuance_method), EIssuanceAlreadyAuthorized);
    self.issuance_methods.insert(issuance_method);
    emit(PressingIssuanceAuthorizedEvent<IssuanceMethod> { pressing_id: cap.pressing_id });
}

public fun revoke_issuance<IssuanceMethod: drop>(self: &mut Pressing, cap: &PressingAdminCap) {
    self.authorize(cap);
    let issuance_method = type_name::with_defining_ids<IssuanceMethod>();
    assert!(self.issuance_methods.contains(&issuance_method), EIssuanceNotAuthorized);
    self.issuance_methods.remove(&issuance_method);
    emit(PressingIssuanceRevokedEvent<IssuanceMethod> { pressing_id: cap.pressing_id });
}

public fun uid_mut(self: &mut Pressing, cap: &PressingAdminCap): &mut UID {
    self.authorize(cap);
    &mut self.id
}

// === Package Functions ===

public(package) fun issue_number<IssuanceMethod: drop>(self: &mut Pressing): u32 {
    assert!(self.is_issuance_authorized<IssuanceMethod>(), EIssuanceNotAuthorized);
    assert!(self.supply < self.max_supply, EMaxSupplyReached);
    self.supply = self.supply + 1;
    self.supply
}

public(package) fun package_uid_mut(self: &mut Pressing): &mut UID {
    &mut self.id
}

// === Private Functions ===

fun authorize(self: &Pressing, cap: &PressingAdminCap) {
    assert!(cap.pressing_id == self.id.to_inner(), EUnauthorized);
}

// === Test Functions ===

#[test_only]
public fun new_for_testing(
    release_id: ID,
    edition: u16,
    max_supply: u32,
    ctx: &mut TxContext,
): (Pressing, PressingAdminCap) {
    let mut id = object::new(ctx);
    let pressing_id = id.to_inner();
    let admin_cap = PressingAdminCap {
        id: derived_object::claim(&mut id, PressingAdminCapKey()),
        pressing_id,
    };
    let pressing = Pressing {
        id,
        release_id,
        edition,
        supply: 0,
        max_supply,
        issuance_methods: vec_set::empty(),
    };
    (pressing, admin_cap)
}

#[test_only]
public fun set_supply_for_testing(self: &mut Pressing, supply: u32) {
    self.supply = supply;
}

#[test_only]
public fun foreign_admin_cap_for_testing(pressing_id: ID, ctx: &mut TxContext): PressingAdminCap {
    PressingAdminCap { id: object::new(ctx), pressing_id }
}

#[test_only]
public fun pressing_created_fields_for_testing(
    event: &PressingCreatedEvent,
): (ID, ID, ID, u16, u32) {
    (
        event.pressing_id,
        event.pressing_admin_cap_id,
        event.release_id,
        event.edition,
        event.max_supply,
    )
}

#[test_only]
public fun pressing_issuance_authorized_fields_for_testing<IssuanceMethod>(
    event: &PressingIssuanceAuthorizedEvent<IssuanceMethod>,
): ID {
    event.pressing_id
}

#[test_only]
public fun pressing_issuance_revoked_fields_for_testing<IssuanceMethod>(
    event: &PressingIssuanceRevokedEvent<IssuanceMethod>,
): ID {
    event.pressing_id
}
