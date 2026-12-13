// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module functional_checks::purchases;

use std::unit_test::{assert_eq, destroy};
use sui::{balance, test_scenario as ts};
use bps::bps;
use miso_music::{composition, recording, release::{Self, Release}};
use miso_party::party::{Self, Party};
use party_featured_pressing::party_featured_pressing;
use party_wallet::party_wallet;
use player::player::{Self, Player, PlayerRegistry};
use player_storage::player_storage;
use player_wallet::player_wallet;
use record::{pressing::{Self, Pressing}, record::Record};
use record_access::record_access::{Self, RecordAccess};
use record_audience_seal::record_audience;
use record_sale::{sale, witness::Witness};
use release_license::release_license::{Self, ReleaseLicense};

public struct Currency() has drop;

#[test]
fun purchased_record_moves_between_inboxes_and_player_storage() {
    let mut s = ts::begin(@0xA);
    player::init_for_testing(s.ctx());
    let (mut artist, artist_cap) = party::new(s.ctx());
    let artist_inbox = party_wallet::inbox_address(&artist);
    let (work, wc) = composition::new(s.ctx());
    let (mut master, mc) = recording::new(&work, s.ctx());
    let (mut album, ac) = release::new(vector[release::new_release_track(&master)], s.ctx());
    let split = vector[bps::new(10_000)];
    let mut license = release_license::new(&mut album, &ac, split);
    license.approve_distributor<Witness>(&ac);
    license.authorize(&mut master, &mc, &album, split);
    assert!(license.is_authorized());
    let (mut pressing, pc) = pressing::new(&mut album, &ac, 1, 2);
    sale::authorize<Currency>(&mut pressing, &pc, &license, 37, 0);
    party_featured_pressing::set_featured_pressing(&mut artist, &artist_cap, &pressing);
    let pid = object::id(&pressing);
    let rid = object::id(&album);
    artist.share();
    work.share();
    master.share();
    album.share();
    license.share();
    pressing.share();
    destroy(wc);
    destroy(mc);
    destroy(ac);
    destroy(pc);
    s.next_tx(@0xB);
    let mut registry = s.take_shared<PlayerRegistry>();
    let player = player::new(&mut registry, s.ctx());
    let inbox = player_wallet::inbox_address(&player);
    player.keep();
    ts::return_shared(registry);
    let album = s.take_shared<Release>();
    let mut pressing = s.take_shared<Pressing>();
    let license = s.take_shared<ReleaseLicense>();
    let payment = balance::create_for_testing<Currency>(37);
    let disc = sale::purchase(&mut pressing, &album, &license, payment);
    assert_eq!(disc.pressing_id(), pid);
    let id = object::id(&disc);
    transfer::public_transfer(disc, artist_inbox);
    ts::return_shared(album);
    ts::return_shared(pressing);
    ts::return_shared(license);
    s.next_tx(@0xA);
    let mut artist = s.take_shared<Party>();
    assert_eq!(party_featured_pressing::featured_pressing(&artist), option::some(pid));
    let ticket = ts::receiving_ticket_by_id<Record>(id);
    let disc = party_wallet::receive(&mut artist, &artist_cap, ticket);
    transfer::public_transfer(disc, inbox);
    ts::return_shared(artist);
    destroy(artist_cap);
    s.next_tx(@0xB);
    let mut player = s.take_from_sender<Player>();
    let disc = player_wallet::receive(&mut player, ts::receiving_ticket_by_id<Record>(id));
    let disc = record_access::new(disc, s.ctx());
    player_storage::store(&mut player, disc, s.ctx());
    s.return_to_sender(player);
    s.next_tx(@0xB);
    let mut player = s.take_from_sender<Player>();
    let access = s.take_shared<RecordAccess>();
    let (disc, receipt) = player_storage::borrow<Record>(&mut player, id);
    assert_eq!(access.release_id(), rid);
    assert_eq!(access.owner(), @0xB);
    assert_eq!(access.edition(), disc.edition());
    assert_eq!(access.number(), disc.number());
    let (mut audience, cap) = record_audience::new(s.ctx());
    let rule = record_audience::new_rule(
        option::some(1), option::some(1), option::some(1), option::some(1),
    );
    audience.set_rule(&cap, rid, rule);
    assert!(audience.admits(rid, disc.edition(), disc.number()));
    player_storage::put_back(&mut player, disc, receipt);
    let item = player_storage::withdraw<Record>(&mut player, id);
    assert_eq!(object::id(&item), id);
    assert!(!player_storage::has_item(&player, id));
    transfer::public_transfer(item, @0xB);
    ts::return_shared(access);
    s.return_to_sender(player);
    destroy(cap);
    audience.share();
    s.end();
}
