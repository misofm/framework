// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module recording_transcode_access::recording_transcode_access;

use miso_music::recording::{Recording, RecordingAdminCap};
use record_access::record_access::RecordAccess;
use recording_transcode::recording_transcode;
use release_license::release_license;
use sui::bcs;

// === Errors ===

const EWrongRecording: u64 = 0;
const EInvalidIdentity: u64 = 1;
const ETranscodeNotFound: u64 = 2;
const EStaleQuilt: u64 = 3;
const ENotOwner: u64 = 4;
const EReleaseNotAuthorized: u64 = 5;
const EUnauthorized: u64 = 6;
const EAccessExpired: u64 = 7;

// === Private Functions ===

entry fun seal_approve_owner<Transcoder>(
    id: vector<u8>,
    recording: &Recording,
    cap: &RecordingAdminCap,
) {
    assert!(cap.recording_id() == object::id(recording), EUnauthorized);
    assert_identity<Transcoder>(id, recording);
}

entry fun seal_approve_record<Transcoder>(
    id: vector<u8>,
    recording: &Recording,
    access: &RecordAccess,
    ctx: &TxContext,
) {
    assert_identity<Transcoder>(id, recording);
    assert!(access.owner() == ctx.sender(), ENotOwner);
    assert!(access.claimed_epoch() == ctx.epoch(), EAccessExpired);
    assert!(
        release_license::has_release_authorization(recording, access.release_id()),
        EReleaseNotAuthorized,
    );
}

fun assert_identity<Transcoder>(id: vector<u8>, recording: &Recording) {
    let mut id = bcs::new(id);
    assert!(id.peel_address() == object::id(recording).to_address(), EWrongRecording);
    let master_blob_id = id.peel_u256();
    let quilt_blob_id = id.peel_u256();
    assert!(id.into_remainder_bytes().is_empty(), EInvalidIdentity);
    assert!(recording_transcode::has_transcode(recording, master_blob_id), ETranscodeNotFound);
    let transcode = recording_transcode::transcode<Transcoder>(
        recording,
        master_blob_id,
    );
    assert!(transcode.data().blob_id() == quilt_blob_id, EStaleQuilt);
}

// === Test Functions ===

#[test_only]
public fun seal_approve_owner_for_testing<Transcoder>(
    id: vector<u8>,
    recording: &Recording,
    cap: &RecordingAdminCap,
) {
    seal_approve_owner<Transcoder>(id, recording, cap)
}

#[test_only]
public fun seal_approve_record_for_testing<Transcoder>(
    id: vector<u8>,
    recording: &Recording,
    access: &RecordAccess,
    ctx: &mut TxContext,
) {
    seal_approve_record<Transcoder>(id, recording, access, ctx)
}
