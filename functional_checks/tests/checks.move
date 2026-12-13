// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module functional_checks::checks;

use std::{type_name, unit_test::{assert_eq, destroy}};
use sui::test_scenario;
use miso_music::{composition, recording, release};
use miso_party::party;
use language_code::language_code;
use party_link::party_link;
use party_name::party_name;
use party_hero::party_hero;
use party_avatar::party_avatar;
use party_profile::party_profile;
use composition_lyrics::composition_lyrics;
use composition_title::composition_title;
use recording_language::recording_language;
use recording_advisory::recording_advisory;
use release_title::release_title;
use release_kind::release_kind;
use release_description::release_description;
use cover_art::cover_art;
use release_cover_art::release_cover_art;
use release_track_iterator::release_track_iterator;
use release_track_data::release_track_data;
use genre::genre;
use party_genre::party_genre;
use recording_genre::recording_genre;
use release_genre::release_genre;
use credit::credit;
use composition_credits::composition_credits;
use recording_credits::recording_credits;
use release_credits::release_credits;
use audio_channel_layout::audio_channel_layout;
use audio_format_pcm::audio_format_pcm;
use party_link_amazon_music::party_link_amazon_music;
use party_link_apple_music::party_link_apple_music;
use party_link_audiomack::party_link_audiomack;
use party_link_bandcamp::party_link_bandcamp;
use party_link_bandsintown::party_link_bandsintown;
use party_link_bluesky::party_link_bluesky;
use party_link_custom::party_link_custom;
use party_link_deezer::party_link_deezer;
use party_link_discord::party_link_discord;
use party_link_email::party_link_email;
use party_link_facebook::party_link_facebook;
use party_link_instagram::party_link_instagram;
use party_link_merch::party_link_merch;
use party_link_patreon::party_link_patreon;
use party_link_songkick::party_link_songkick;
use party_link_soundcloud::party_link_soundcloud;
use party_link_spotify::party_link_spotify;
use party_link_threads::party_link_threads;
use party_link_tidal::party_link_tidal;
use party_link_tiktok::party_link_tiktok;
use party_link_twitch::party_link_twitch;
use party_link_website::party_link_website;
use party_link_x::party_link_x;
use party_link_youtube::party_link_youtube;
use party_link_youtube_music::party_link_youtube_music;
use composition_credits::composition_party_role;
use recording_credits::recording_party_role;
use release_credits::release_party_role;

public struct Walk() has drop;

#[test]
fun all_platform_links_round_trip_together() {
    let ctx = &mut tx_context::dummy();
    let (mut artist, cap) = party::new(ctx);
    let mut links = party_link::new();
    let mut keys = vector[];
    let mut contents = vector[];
    keys.push_back(type_name::with_defining_ids<party_link_amazon_music::AmazonMusic>());
    party_link_amazon_music::add(&mut links, b"B001BKZ4W6".to_string());
    contents.push_back(b"B001BKZ4W6");
    keys.push_back(type_name::with_defining_ids<party_link_apple_music::AppleMusic>());
    party_link_apple_music::add(&mut links, b"1061309563".to_string());
    contents.push_back(b"1061309563");
    keys.push_back(type_name::with_defining_ids<party_link_audiomack::Audiomack>());
    party_link_audiomack::add(&mut links, b"boniver".to_string());
    contents.push_back(b"boniver");
    keys.push_back(type_name::with_defining_ids<party_link_bandcamp::Bandcamp>());
    party_link_bandcamp::add(&mut links, b"boniver".to_string());
    contents.push_back(b"boniver");
    keys.push_back(type_name::with_defining_ids<party_link_bandsintown::Bandsintown>());
    party_link_bandsintown::add(&mut links, b"12345".to_string());
    contents.push_back(b"12345");
    keys.push_back(type_name::with_defining_ids<party_link_bluesky::Bluesky>());
    party_link_bluesky::add(&mut links, b"boniver.bsky.social".to_string());
    contents.push_back(b"boniver.bsky.social");
    keys.push_back(type_name::with_defining_ids<party_link_custom::Custom>());
    party_link_custom::add(
        &mut links,
        vector[b"A".to_string(), b"B".to_string()],
        vector[b"one".to_string(), b"two".to_string()],
    );
    contents.push_back(vector[2, 1, 65, 3, 111, 110, 101, 1, 66, 3, 116, 119, 111]);
    keys.push_back(type_name::with_defining_ids<party_link_deezer::Deezer>());
    party_link_deezer::add(&mut links, b"1312".to_string());
    contents.push_back(b"1312");
    keys.push_back(type_name::with_defining_ids<party_link_discord::Discord>());
    party_link_discord::add(&mut links, b"abc123".to_string());
    contents.push_back(b"abc123");
    keys.push_back(type_name::with_defining_ids<party_link_email::Email>());
    party_link_email::add(&mut links, b"hello@boniver.org".to_string());
    contents.push_back(b"hello@boniver.org");
    keys.push_back(type_name::with_defining_ids<party_link_facebook::Facebook>());
    party_link_facebook::add(&mut links, b"boniver".to_string());
    contents.push_back(b"boniver");
    keys.push_back(type_name::with_defining_ids<party_link_instagram::Instagram>());
    party_link_instagram::add(&mut links, b"boniver".to_string());
    contents.push_back(b"boniver");
    keys.push_back(type_name::with_defining_ids<party_link_merch::Merch>());
    party_link_merch::add(&mut links, b"https://shop.boniver.org".to_string());
    contents.push_back(b"https://shop.boniver.org");
    keys.push_back(type_name::with_defining_ids<party_link_patreon::Patreon>());
    party_link_patreon::add(&mut links, b"boniver".to_string());
    contents.push_back(b"boniver");
    keys.push_back(type_name::with_defining_ids<party_link_songkick::Songkick>());
    party_link_songkick::add(&mut links, b"12345".to_string());
    contents.push_back(b"12345");
    keys.push_back(type_name::with_defining_ids<party_link_soundcloud::SoundCloud>());
    party_link_soundcloud::add(&mut links, b"boniver".to_string());
    contents.push_back(b"boniver");
    keys.push_back(type_name::with_defining_ids<party_link_spotify::Spotify>());
    party_link_spotify::add(&mut links, b"4LEiUm1SRbFMgfqnQTwUbQ".to_string());
    contents.push_back(b"4LEiUm1SRbFMgfqnQTwUbQ");
    keys.push_back(type_name::with_defining_ids<party_link_threads::Threads>());
    party_link_threads::add(&mut links, b"boniver".to_string());
    contents.push_back(b"boniver");
    keys.push_back(type_name::with_defining_ids<party_link_tidal::Tidal>());
    party_link_tidal::add(&mut links, b"4567213".to_string());
    contents.push_back(b"4567213");
    keys.push_back(type_name::with_defining_ids<party_link_tiktok::TikTok>());
    party_link_tiktok::add(&mut links, b"boniver".to_string());
    contents.push_back(b"boniver");
    keys.push_back(type_name::with_defining_ids<party_link_twitch::Twitch>());
    party_link_twitch::add(&mut links, b"boniver".to_string());
    contents.push_back(b"boniver");
    keys.push_back(type_name::with_defining_ids<party_link_website::Website>());
    party_link_website::add(&mut links, b"https://boniver.org".to_string());
    contents.push_back(b"https://boniver.org");
    keys.push_back(type_name::with_defining_ids<party_link_x::X>());
    party_link_x::add(&mut links, b"boniver".to_string());
    contents.push_back(b"boniver");
    keys.push_back(type_name::with_defining_ids<party_link_youtube::YouTube>());
    party_link_youtube::add(&mut links, b"UCq4oRMIW2mB2u0gYhEd4h6g".to_string());
    contents.push_back(b"UCq4oRMIW2mB2u0gYhEd4h6g");
    keys.push_back(type_name::with_defining_ids<party_link_youtube_music::YouTubeMusic>());
    party_link_youtube_music::add(&mut links, b"UCq4oRMIW2mB2u0gYhEd4h6g".to_string());
    contents.push_back(b"UCq4oRMIW2mB2u0gYhEd4h6g");
    party_link::set_links(&mut artist, &cap, links);
    let (stored, data) = party_link::links(&artist).into_keys_values();
    assert_eq!(stored, keys);
    assert_eq!(data, contents);
    party_link::set_links(&mut artist, &cap, party_link::new());
    assert!(party_link::links(&artist).is_empty());
    destroy(artist);
    destroy(cap);
}

#[test]
fun credits_and_genres_are_independent_across_the_catalog() {
    let mut ts = test_scenario::begin(@0xA);
    genre::init_for_testing(ts.ctx());
    ts.next_tx(@0xB);
    let mut registry = ts.take_shared<genre::GenreRegistry>();
    let jazz = genre::new(&mut registry, b"JAZZ".to_string());
    let gid = object::id(&jazz);
    let (mut artist, ac) = party::new(ts.ctx());
    let id = object::id(&artist);
    let name = b"Trio".to_string();
    let en = language_code::new(b"en".to_string());
    party_name::set_name(&mut artist, &ac, name);
    party_hero::set_hero(&mut artist, &ac, 17);
    party_avatar::set_avatar(&mut artist, &ac, 18);
    party_profile::set_profile(
        &mut artist, &ac, name, option::none(), option::none(), vector[en],
    );
    party_genre::add_genre(&mut artist, &ac, &jazz);
    let (mut work, wc) = composition::new(ts.ctx());
    composition_title::set_title(&mut work, &wc, b"Work".to_string());
    composition_lyrics::set_lyrics(&mut work, &wc, en, b"abc");
    composition_credits::add_credit(
        &mut work, &wc, &artist,
        credit::new(name, vector[composition_party_role::new_composer_role()]),
    );
    let (mut master, mc) = recording::new(&work, ts.ctx());
    recording_credits::add_credit(
        &mut master, &mc, &artist,
        credit::new(name, vector[recording_party_role::new_primary_role()]),
    );
    recording_genre::add_genre(&mut master, &mc, &jazz);
    recording_advisory::set_advisory(&mut master, &mc, recording_advisory::not_explicit());
    recording_language::set_languages(&mut master, &mc, vector[en]);
    let (mut album, rc) = release::new(vector[release::new_release_track(&master)], ts.ctx());
    release_title::set_title(&mut album, &rc, b"Album".to_string());
    release_description::set_description(&mut album, &rc, b"Live".to_string());
    release_kind::set_kind(&mut album, &rc, b"Single".to_string());
    release_genre::add_genre(&mut album, &rc, &jazz);
    release_credits::add_credit(
        &mut album, &rc, &artist,
        credit::new(name, vector[release_party_role::new_primary_role()]),
    );
    assert!(release_credits::credits(&album).contains(&id));
    assert!(recording_genre::has_genre(&master, gid));
    assert_eq!(party_hero::hero(&artist), 17);
    assert_eq!(*party_name::name(&artist), name);
    assert_eq!(*composition_lyrics::lyrics(&work, en), b"abc");
    assert_eq!(*release_description::description(&album), b"Live".to_string());
    party_hero::clear_hero(&mut artist, &ac);
    party_name::set_name(&mut artist, &ac, b"Quartet".to_string());
    recording_genre::remove_genre(&mut master, &mc, gid);
    release_credits::remove_credit(&mut album, &rc, id);
    assert!(!release_credits::has_credits(&album));
    composition_lyrics::clear_lyrics(&mut work, &wc, en);
    release_description::clear_description(&mut album, &rc);
    assert!(!party_hero::has_hero(&artist));
    assert!(!recording_genre::has_genre(&master, gid));
    assert!(!composition_lyrics::has_lyrics(&work, en));
    assert!(!release_description::has_description(&album));
    assert_eq!(party_avatar::avatar(&artist), 18);
    assert_eq!(*party_name::name(&artist), b"Quartet".to_string());
    assert_eq!(party_profile::profile(&artist).languages(), vector[en]);
    assert!(party_genre::has_genre(&artist, gid));
    assert!(release_genre::has_genre(&album, gid));
    assert!(recording_credits::is_primary_artist(&master, id));
    assert_eq!(*composition_credits::credits(&work).get(&id).display_name(), name);
    assert_eq!(*recording_language::languages(&master), vector[en]);
    assert!(recording_advisory::advisory(&master).is_not_explicit());
    assert_eq!(*composition_title::title(&work), b"Work".to_string());
    assert_eq!(*release_title::title(&album), b"Album".to_string());
    assert_eq!(*release_kind::kind(&album), b"Single".to_string());
    destroy(ac);
    destroy(wc);
    destroy(mc);
    destroy(rc);
    artist.share();
    work.share();
    master.share();
    album.share();
    genre::freeze_genre(jazz);
    test_scenario::return_shared(registry);
    ts.end();
}

#[test]
fun track_data_iterator_and_cover_follow_the_same_order() {
    let ctx = &mut tx_context::dummy();
    let (work, wc) = composition::new(ctx);
    let (a, ac) = recording::new(&work, ctx);
    let (b, bc) = recording::new(&work, ctx);
    let (mut album, cap) = release::new(
        vector[release::new_release_track(&b), release::new_release_track(&a)], ctx,
    );
    let mut ids = release_track_data::filled(&album, object::id(&work));
    let mut walk = release_track_iterator::new(&album, Walk());
    let base = cover_art::new(10, option::none());
    let special = cover_art::new(11, option::some(12));
    release_cover_art::set_cover(&mut album, &cap, base);
    release_cover_art::set_track_cover(&mut album, &cap, 1, special);
    while (walk.remaining() > 0) {
        let i = walk.position();
        *ids.borrow_mut(i) = walk.next(Walk());
    };
    walk.finish(Walk());
    assert_eq!(*ids.borrow(0), object::id(&b));
    assert_eq!(*ids.borrow(1), object::id(&a));
    assert_eq!(release_cover_art::track_cover(&album, 0), option::some(base));
    assert_eq!(release_cover_art::track_cover(&album, 1), option::some(special));
    release_cover_art::clear_track_cover(&mut album, &cap, 1);
    assert_eq!(release_cover_art::track_cover(&album, 1), option::some(base));
    destroy(album);
    destroy(cap);
    destroy(work);
    destroy(wc);
    destroy(a);
    destroy(ac);
    destroy(b);
    destroy(bc);
}

#[test]
fun pcm_duration_uses_per_channel_samples() {
    let digest = vector::tabulate!(32, |i| i as u8);
    let layout = audio_channel_layout::new(vector[0, 1]);
    let samples = vector[44_099u64, 44_100, 44_101, 66_150];
    let expected = vector[999u64, 1_000, 1_000, 1_500];
    4u64.do!(|i| {
        let pcm = audio_format_pcm::new(2, 24, 44_100, samples[i], digest);
        assert_eq!(pcm.channels() as u64, layout.speakers().length());
        assert_eq!(pcm.duration_ms(), expected[i]);
    });
}
