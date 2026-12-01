// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

#[test_only]
module audio_verifier::audio_verifier_tests;

use audio_channel_layout::audio_channel_layout::{Self, ChannelLayout};
use audio_format_pcm::audio_format_pcm::{Self, Pcm};
use audio_verifier::audio_verifier::{Self, AUDIO_VERIFIER, AudioVerifier, AudioVerifiedEvent};
use enclave::enclave::{Self, EnclavePolicy, EnclavePolicyAdminCap};
use miso_music::recording::{Self, Recording, RecordingAdminCap};
use ori::confidentiality;
use recording_master::recording_master;
use std::{bcs, unit_test::{assert_eq, destroy}};
use sui::{event, test_scenario};

// === Constants ===

const PUBLISHER: address = @0xA;

const PK: vector<u8> = x"ea4a6c63e29c520abef5507b132ec5f9954776aebebe7b92421eea691446d22c";
const OTHER_PK: vector<u8> = x"6e7a1cdd29b0b78fd13af4c5598feff4ef2a97166e3ca6f2e4fbfccd80505bf1";
const SIGNED_AT_MS: u64 = 1_750_000_000_000;
const POLICY_VERSION: u64 = 1;
const PCR: vector<u8> =
    x"010101010101010101010101010101010101010101010101010101010101010101010101010101010101010101010101";
const OTHER_PCR: vector<u8> =
    x"020202020202020202020202020202020202020202020202020202020202020202020202020202020202020202020202";

const RECORDING: address = @0x381dd9078c322a4663c392761a0211b527c127b29583851217f948d62131f409;
const OTHER_RECORDING: address =
    @0xc0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0;
const CHANNELS: u8 = 2;
const BIT_DEPTH: u8 = 24;
const SAMPLE_RATE_HZ: u32 = 48_000;
const SAMPLES_PER_CHANNEL: u64 = 480_000;
const PCM_DIGEST: vector<u8> = x"1111111111111111111111111111111111111111111111111111111111111111";
const CHANNEL_LAYOUT: vector<u8> = x"0001";
const BLOB_ID: u256 = 0x000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f;
const SEALED_DEK: vector<u8> =
    x"5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e";

const AUDIO_PAYLOAD: vector<u8> =
    x"381dd9078c322a4663c392761a0211b527c127b29583851217f948d62131f409021880bb000000530700000000002011111111111111111111111111111111111111111111111111111111111111110200011f1e1d1c1b1a191817161514131211100f0e0d0c0b0a09080706050403020100285e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e";
const AUDIO_MESSAGE: vector<u8> =
    x"0000dc207497010000381dd9078c322a4663c392761a0211b527c127b29583851217f948d62131f409021880bb000000530700000000002011111111111111111111111111111111111111111111111111111111111111110200011f1e1d1c1b1a191817161514131211100f0e0d0c0b0a09080706050403020100285e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e";
const AUDIO_SIGNATURE: vector<u8> =
    x"bfd8d445c01a31bf4d6b4b84dc5dfa750f2988b5baac703565298de93ad38bdb9b62185113980baae15755320e74f0183b81ae37da2e1a47a2542e3b70d64206";
const AUDIO_OTHER_INTENT_SIGNATURE: vector<u8> =
    x"a00575a9cb1be8351195fa6314957bc94c1fc28763f3a0fbe929e3211b8f67e0b08c7b0266166d88f2c64374dfeebb10db821c25b38175c590ab0753a6b00407";
const OTHER_RECORDING_SIGNATURE: vector<u8> =
    x"135bae420a430120e58359951ee1be357424a8bad591251179a0cf194e44070ef8865af5864fe5f737802a3b62f59810daa8db8dd4860e6b44929eb1c7df980f";
const SHORT_LAYOUT_SIGNATURE: vector<u8> =
    x"5ce016f28c831f503ac1d3533619a7dac0430024066618af9d89dec31b930b526b2174199b04eeb0c9ece39198d3bce2adc1669a1089115e4b08b4a47b7c3e00";
const REPEATED_SPEAKER_SIGNATURE: vector<u8> =
    x"1f4b0a76fc1bcce1e1eb58da39718764885bb2bd18f6772c13afb9a53eb3ff3ec95b605cc28af08a03041f40560f44c89b198780b9702ca2e93826749879ea07";
const BAD_BIT_DEPTH_SIGNATURE: vector<u8> =
    x"a4611cfbc3f1b5e464a55beec9fb2b661fe907073ea269edd3540fcc18bcfa798fd881d951be2ceec59fc07f7645a35039cade52a94288744402c17d291aa00e";
const EMPTY_SEALED_DEK_SIGNATURE: vector<u8> =
    x"9d9f02b29c1a280acfde7e55f934a443ffcf54114f0d3a82bf8f917734bba2b15032f5e953ca17e486b1c66ff1dd8e39b4c62e15f2cb175cbe0f97eecf4e7700";

// === Helpers ===

public struct Facts has copy, drop {
    recording_id: address,
    bit_depth: u8,
    samples_per_channel: u64,
    channel_layout: vector<u8>,
    sealed_dek: vector<u8>,
    pk: vector<u8>,
    timestamp_ms: u64,
    signature: vector<u8>,
}

public struct World {
    recording: Recording,
    recording_cap: RecordingAdminCap,
    policy: EnclavePolicy<AUDIO_VERIFIER>,
    policy_cap: EnclavePolicyAdminCap<AUDIO_VERIFIER>,
}

fun signed(): Facts {
    Facts {
        recording_id: RECORDING,
        bit_depth: BIT_DEPTH,
        samples_per_channel: SAMPLES_PER_CHANNEL,
        channel_layout: CHANNEL_LAYOUT,
        sealed_dek: SEALED_DEK,
        pk: PK,
        timestamp_ms: SIGNED_AT_MS,
        signature: AUDIO_SIGNATURE,
    }
}

fun world(ctx: &mut TxContext): World {
    let (recording, recording_cap) = recording::new_for_testing(
        object::id_from_address(@0xC0FFEE),
        ctx,
    );
    let (mut policy, policy_cap) = enclave::new_for_testing<AUDIO_VERIFIER>(ctx);
    policy.set_pcrs(&policy_cap, PCR, PCR, PCR);
    policy.register_for_testing(PK, POLICY_VERSION);
    World { recording, recording_cap, policy, policy_cap }
}

fun verify(world: &mut World, facts: Facts) {
    let World { recording, recording_cap, policy, .. } = world;
    audio_verifier::verify_audio(
        policy,
        recording,
        recording_cap,
        facts.recording_id,
        CHANNELS,
        facts.bit_depth,
        SAMPLE_RATE_HZ,
        facts.samples_per_channel,
        PCM_DIGEST,
        facts.channel_layout,
        BLOB_ID,
        facts.sealed_dek,
        facts.pk,
        facts.timestamp_ms,
        facts.signature,
    );
}

fun finish(world: World) {
    let World { recording, recording_cap, policy, policy_cap } = world;
    destroy(recording);
    destroy(recording_cap);
    destroy(policy);
    destroy(policy_cap);
}

fun verify_with(facts: Facts) {
    let mut world = world(&mut tx_context::dummy());
    verify(&mut world, facts);
    finish(world);
}

// === Layout ===

#[test]
fun init_shares_an_unset_policy_and_sends_its_cap() {
    let mut scenario = test_scenario::begin(PUBLISHER);
    audio_verifier::init_for_testing(scenario.ctx());
    scenario.next_tx(PUBLISHER);
    let policy = scenario.take_shared<EnclavePolicy<AUDIO_VERIFIER>>();
    assert!(policy.pcr0().is_empty());
    assert_eq!(policy.version(), 0);
    test_scenario::return_shared(policy);
    let cap = scenario.take_from_sender<EnclavePolicyAdminCap<AUDIO_VERIFIER>>();
    destroy(cap);
    scenario.end();
}

#[test]
fun audio_payload_bcs_matches_the_signed_vector() {
    let payload = audio_verifier::new_audio_payload_for_testing(
        RECORDING,
        CHANNELS,
        BIT_DEPTH,
        SAMPLE_RATE_HZ,
        SAMPLES_PER_CHANNEL,
        PCM_DIGEST,
        CHANNEL_LAYOUT,
        BLOB_ID,
        SEALED_DEK,
    );
    assert_eq!(bcs::to_bytes(&payload), AUDIO_PAYLOAD);
    let message = enclave::create_intent_message(0, SIGNED_AT_MS, payload);
    assert_eq!(bcs::to_bytes(&message), AUDIO_MESSAGE);
}

#[test]
fun the_blob_id_is_its_little_endian_bytes() {
    let blob_id = BLOB_ID;
    assert_eq!(
        bcs::to_bytes(&blob_id),
        x"1f1e1d1c1b1a191817161514131211100f0e0d0c0b0a09080706050403020100",
    );
}

// === Verify Audio ===

#[test]
fun verify_audio_attaches_the_signed_facts_to_the_recording() {
    let mut world = world(&mut tx_context::dummy());
    assert_eq!(object::id(&world.recording).to_address(), RECORDING);
    verify(&mut world, signed());
    let audio = recording_master::master<AudioVerifier, Pcm, ChannelLayout>(
        &world.recording,
        BLOB_ID,
    );
    let format = audio.format();
    assert_eq!(format.channels(), CHANNELS);
    assert_eq!(format.bit_depth(), BIT_DEPTH);
    assert_eq!(format.sample_rate_hz(), SAMPLE_RATE_HZ);
    assert_eq!(format.samples_per_channel(), SAMPLES_PER_CHANNEL);
    assert_eq!(*format.digest(), PCM_DIGEST);
    assert_eq!(format.duration_ms(), 10_000);
    assert_eq!(*audio.layout().speakers(), CHANNEL_LAYOUT);
    assert_eq!(audio.data().blob_id(), BLOB_ID);
    assert_eq!(*audio.data().blob_confidentiality().sealed_dek(), SEALED_DEK);
    finish(world);
}

#[test]
fun verify_audio_emits_the_verification_and_the_facts() {
    let mut world = world(&mut tx_context::dummy());
    verify(&mut world, signed());
    let audio = recording_master::master<AudioVerifier, Pcm, ChannelLayout>(
        &world.recording,
        BLOB_ID,
    );
    let events = event::events_by_type<AudioVerifiedEvent>();
    assert_eq!(events.length(), 1);
    let (
        pk,
        policy_version,
        verified_at_ms,
        recording_id,
        format,
        layout,
        data,
    ) = audio_verifier::audio_verified_fields_for_testing(&events[0]);
    assert_eq!(pk, PK);
    assert_eq!(policy_version, POLICY_VERSION);
    assert_eq!(verified_at_ms, SIGNED_AT_MS);
    assert_eq!(recording_id, object::id(&world.recording));
    assert_eq!(format, *audio.format());
    assert_eq!(layout, *audio.layout());
    assert_eq!(data, *audio.data());
    assert_eq!(
        format,
        audio_format_pcm::new(
            CHANNELS,
            BIT_DEPTH,
            SAMPLE_RATE_HZ,
            SAMPLES_PER_CHANNEL,
            PCM_DIGEST,
        ),
    );
    assert_eq!(layout, audio_channel_layout::new(CHANNEL_LAYOUT));
    finish(world);
}

#[test, expected_failure(abort_code = recording_master::EMasterAlreadyAdded)]
fun the_same_signature_cannot_attach_twice() {
    let mut world = world(&mut tx_context::dummy());
    verify(&mut world, signed());
    verify(&mut world, signed());
    finish(world);
}

#[test, expected_failure(abort_code = audio_verifier::EWrongRecording)]
fun verify_audio_rejects_facts_signed_for_another_recording() {
    let mut facts = signed();
    facts.recording_id = OTHER_RECORDING;
    facts.signature = OTHER_RECORDING_SIGNATURE;
    verify_with(facts);
}

#[test, expected_failure(abort_code = recording::EUnauthorized)]
fun verify_audio_rejects_a_foreign_recording_cap() {
    let ctx = &mut tx_context::dummy();
    let mut world = world(ctx);
    let (_other, other_cap) = recording::new_for_testing(
        object::id_from_address(@0xBEEF),
        ctx,
    );
    audio_verifier::verify_audio(
        &world.policy,
        &mut world.recording,
        &other_cap,
        RECORDING,
        CHANNELS,
        BIT_DEPTH,
        SAMPLE_RATE_HZ,
        SAMPLES_PER_CHANNEL,
        PCM_DIGEST,
        CHANNEL_LAYOUT,
        BLOB_ID,
        SEALED_DEK,
        PK,
        SIGNED_AT_MS,
        AUDIO_SIGNATURE,
    );
    destroy(_other);
    destroy(other_cap);
    finish(world);
}

// === Signature Aborts ===

#[test, expected_failure(abort_code = enclave::EInvalidSignature)]
fun verify_audio_rejects_facts_the_enclave_did_not_sign() {
    let mut facts = signed();
    facts.samples_per_channel = SAMPLES_PER_CHANNEL + 1;
    verify_with(facts);
}

#[test, expected_failure(abort_code = enclave::EInvalidSignature)]
fun verify_audio_rejects_another_layout() {
    let mut facts = signed();
    facts.channel_layout = x"0100";
    verify_with(facts);
}

#[test, expected_failure(abort_code = enclave::EInvalidSignature)]
fun verify_audio_rejects_another_sealed_dek() {
    let mut facts = signed();
    facts.sealed_dek = x"5e";
    verify_with(facts);
}

#[test, expected_failure(abort_code = enclave::EInvalidSignature)]
fun verify_audio_rejects_another_timestamp() {
    let mut facts = signed();
    facts.timestamp_ms = SIGNED_AT_MS + 1;
    verify_with(facts);
}

#[test, expected_failure(abort_code = enclave::EInvalidSignature)]
fun verify_audio_rejects_a_bad_signature() {
    let mut signature = AUDIO_SIGNATURE;
    let byte = &mut signature[0];
    *byte = *byte ^ 1;
    let mut facts = signed();
    facts.signature = signature;
    verify_with(facts);
}

#[test, expected_failure(abort_code = enclave::EInvalidSignature)]
fun verify_audio_rejects_the_facts_signed_under_another_intent() {
    let mut facts = signed();
    facts.signature = AUDIO_OTHER_INTENT_SIGNATURE;
    verify_with(facts);
}

#[test, expected_failure(abort_code = enclave::EInvalidSignature)]
fun verify_audio_rejects_another_enclave_key() {
    let mut world = world(&mut tx_context::dummy());
    world.policy.register_for_testing(OTHER_PK, POLICY_VERSION);
    let mut facts = signed();
    facts.pk = OTHER_PK;
    verify(&mut world, facts);
    finish(world);
}

#[test, expected_failure(abort_code = enclave::EEnclaveNotRegistered)]
fun verify_audio_rejects_an_unregistered_key() {
    let mut facts = signed();
    facts.pk = OTHER_PK;
    verify_with(facts);
}

#[test, expected_failure(abort_code = enclave::EStaleEnclave)]
fun verify_audio_rejects_a_key_from_a_retired_image() {
    let mut world = world(&mut tx_context::dummy());
    let World { policy, policy_cap, .. } = &mut world;
    policy.set_pcrs(policy_cap, PCR, PCR, OTHER_PCR);
    verify(&mut world, signed());
    finish(world);
}

// === Fact Aborts ===

#[test, expected_failure(abort_code = audio_verifier::ELayoutMismatch)]
fun verify_audio_rejects_a_layout_shorter_than_the_channels() {
    let mut facts = signed();
    facts.channel_layout = x"00";
    facts.signature = SHORT_LAYOUT_SIGNATURE;
    verify_with(facts);
}

#[test, expected_failure(abort_code = audio_channel_layout::EDuplicateSpeaker)]
fun verify_audio_rejects_a_repeated_speaker() {
    let mut facts = signed();
    facts.channel_layout = x"0000";
    facts.signature = REPEATED_SPEAKER_SIGNATURE;
    verify_with(facts);
}

#[test, expected_failure(abort_code = audio_format_pcm::EInvalidBitDepth)]
fun verify_audio_rejects_malformed_pcm_facts() {
    let mut facts = signed();
    facts.bit_depth = 33;
    facts.signature = BAD_BIT_DEPTH_SIGNATURE;
    verify_with(facts);
}

#[test, expected_failure(abort_code = confidentiality::EEmptySealedDek)]
fun verify_audio_rejects_an_empty_sealed_dek() {
    let mut facts = signed();
    facts.sealed_dek = vector[];
    facts.signature = EMPTY_SEALED_DEK_SIGNATURE;
    verify_with(facts);
}
