// Copyright (c) Miso Labs, Inc.
// SPDX-License-Identifier: FSL-1.1-ALv2

module record_sale_allowance::witness;

use std::internal::{Self, Permit};

// === Structs ===

public struct Witness() has drop;

// === Package Functions ===

public(package) fun permit(): Permit<Witness> {
    internal::permit()
}
