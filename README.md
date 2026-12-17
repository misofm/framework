# Miso Framework

Everything Miso builds on Sui on top of the neutral protocols ([`music-protocol`](https://github.com/misofm/music-protocol) and [`party-protocol`](https://github.com/misofm/party-protocol)): the economic model for music, metadata extensions for works and parties, Records and their sale, the listener's Player, and the shared libraries they use.

## Packages

Each directory is a separate Move package with its own manifest, published and versioned on its own.

### Economics

| Package | What it does |
|---|---|
| [`composition_share`](composition_share) | Lazily issues a composition's canonical fixed-supply native shares (100M at 6 decimals) and defines its canonical-issuance check. |
| [`recording_share`](recording_share) | Lazily issues a recording's canonical fixed-supply native shares (100M at 6 decimals) and defines its canonical-issuance check. |
| [`royalty_pool`](royalty_pool) | One pool per work per currency. Holders stake the work's canonical native shares and claim their pro-rata cut of everything paid in. |
| [`recording_revenue_share`](recording_revenue_share) | A recording gives its composition a share of itself, permanently, at the rate the composition publishes. The composition holds the shares as a stake in the recording's pool. |
| [`release_license`](release_license) | A release's license from its recordings: splits set once, each recording's authorization, and the release's revenue, collected at the license and forwarded to each track's pool. |
| [`royalty_grant`](royalty_grant) | Locks a stake and grants a share of its royalties to a recipient until an amount is repaid or a term ends, then returns the stake. For advances paid off-chain, producer points and pledges. |
| [`royalty_advance`](royalty_advance) | An on-chain advance: a provider's escrowed payment, exchanged for a `royalty_grant` on the rights holder's stake. |

### Music extensions

Optional typed data on a `miso_music` `Composition`, `Recording`, or `Release`, one concern per package.

| Package | What it does |
|---|---|
| [`composition_credits`](composition_credits) | Songwriting and publishing attribution keyed by Party ID. |
| [`composition_lyrics`](composition_lyrics) | Zstd-compressed lyrics keyed by ISO 639-1 language code. |
| [`composition_title`](composition_title) | The composition's preferred title. |
| [`recording_advisory`](recording_advisory) | Explicit or not-explicit advisory classification. |
| [`recording_credits`](recording_credits) | Performance and production credits, including primary and featured artist roles. |
| [`recording_genre`](recording_genre) | Genre classification of the master, one dynamic field per genre. |
| [`recording_language`](recording_language) | Ordered ISO 639-1 language metadata; an empty list explicitly denotes instrumental content. |
| [`recording_master`](recording_master) | A recording's masters: attested, encrypted Audio stored on the recording by Walrus blob ID, which the owner can add and remove. |
| [`recording_master_seal`](recording_master_seal) | Legacy, superseded by `recording_master_access`: the first Seal policy for a recording's masters, for its admin only. |
| [`recording_master_access`](recording_master_access) | Who may decrypt masters: the recording's admin, and an enclave for one job under the admin's grant, pinned to the image trusted at grant time. |
| [`recording_transcode`](recording_transcode) | A recording's current transcode per master: an encrypted HLS quilt and a plain preview blob, typed by its transcoder. |
| [`recording_transcode_access`](recording_transcode_access) | The listener Seal policy for a recording's transcodes: its admin, and Record holders of any release the recording authorized. |
| [`release_cover_art`](release_cover_art) | Release-level cover art with optional per-track overrides. |
| [`release_credits`](release_credits) | Primary and featured top-line artist billing keyed by Party ID. |
| [`release_description`](release_description) | Bounded free-text editorial description. |
| [`release_genre`](release_genre) | Release-level genre classification, one dynamic field per genre. |
| [`release_kind`](release_kind) | Bounded free-text release classification such as Album, EP, or Mixtape. |
| [`release_title`](release_title) | The release's preferred title. |

### Party extensions and actions

Profile slices and relations on a `miso_party` `Party`, plus the `party_wallet` Action.

| Package | What it does |
|---|---|
| [`party_name`](party_name) | Display name: one `String`. |
| [`party_avatar`](party_avatar) | Avatar image: one Walrus blob ID. |
| [`party_hero`](party_hero) | Hero (banner) image: one Walrus blob ID. |
| [`party_featured_pressing`](party_featured_pressing) | Featured Record: one `Pressing` ID, proven a real pressing at write time. |
| [`party_profile`](party_profile) | Profile card: `bio_short`, `bio_long`, `country`, `languages`. |
| [`party_link`](party_link) | Ordered links to the party's profiles on other platforms; each platform is its own package in [`party_link/platforms`](party_link/platforms). |
| [`party_genre`](party_genre) | Genre tags, one dynamic field per genre, proven at write time against the `genre` vocabulary. |
| [`party_group`](party_group) | Optional two-sided group membership: each Party stores its own half, with owned invite objects, join, decline, leave, and removal. |
| [`party_wallet`](party_wallet) | Receive Party-addressed `key + store` objects and coins, or redeem Party accumulator funds, returning every asset to the caller. |

### Records

| Package | What it does |
|---|---|
| [`record`](record) | One `Pressing` per edition, with issuance method selection, license checks and one numbered `Record` per issuance. |
| [`record_sale`](record_sale) | First-party fixed-price sales of Records that open at a start time, with proceeds forwarded to the tracks' royalty pools. |
| [`record_delivery`](record_delivery) | A pressing administrator issues a complimentary Record directly to a recipient. |
| [`record_sale_allowance`](record_sale_allowance) | `record_sale` purchases for a named recipient, paid from a funder's balance under a `sui::allowance` that can spend on nothing else. |
| [`record_access`](record_access) | A Record's shared access token, claimed by its owner, which Seal policies read. |
| [`record_audience_seal`](record_audience_seal) | Reusable, cap-edited Seal audiences: holders of chosen releases within edition and number bounds. |

### Player

| Package | What it does |
|---|---|
| [`player`](player) | A listener's on-chain root: one `Player` per address, derived from a registry and kept by its owner, which other packages extend. |
| [`player_wallet`](player_wallet) | Receive Player-addressed `key + store` objects and coins, or redeem Player accumulator funds, returning every asset to the caller. |
| [`player_storage`](player_storage) | Objects kept inside a Player, readable by other packages and withdrawable only while no extension holds a typed lock. |

### Accounts

| Package | What it does |
|---|---|
| [`account`](account) | Account cards: discovery records minted to every member of the multisig an account sets as its address alias, so any one member key can find the account. |

### Libraries

Shared building blocks. They attach nothing themselves.

| Package | What it does |
|---|---|
| [`audio`](audio) | `Audio<AudioVerifier, Format, Layout>`: attested audio, a format and channel layout plus the Walrus blob of the file. |
| [`audio_format_pcm`](audio_format_pcm) | The `Pcm` format: channels, bit depth, sample rate, length and BLAKE3 digest of integer PCM. |
| [`audio_format_aac_hls`](audio_format_aac_hls) | Unused since the transcode records of Design v3: the `AacHls` format of the first transcode generation. |
| [`audio_channel_layout`](audio_channel_layout) | The `ChannelLayout`: the speaker position of each channel, as WAVE channel-mask codes. |
| [`enclave`](enclave) | `EnclavePolicy<App>`: verifies AWS Nitro enclave attestations and enclave-signed messages. A PCR change retires every older enclave key. Apache-2.0. |
| [`audio_verifier`](audio_verifier) | The `AudioVerifier`: creates an encrypted PCM `Audio` from facts signed by the Nautilus enclave in [`misofm/audio-verifier-enclave`](https://github.com/misofm/audio-verifier-enclave). |
| [`audio_transcoder`](audio_transcoder) | The `AudioTranscoder`: the owner's transcode request, and a recording's transcode verified from facts signed by the transcoder enclave in [`misofm/audio-transcoder-enclave`](https://github.com/misofm/audio-transcoder-enclave). |
| [`credit`](credit) | `Credit<Role>`: a party's credit on a work, a display name with one or more roles. |
| [`genre`](genre) | A canonical genre vocabulary as first-class on-chain objects. |
| [`cover_art`](cover_art) | The `CoverArt` value type: a still image plus an optional animation, each a Walrus blob ID. |
| [`escrow`](escrow) | Peer-to-peer transfer of any `key + store` object that the recipient accepts before the sender completes it. |
| [`release_track_data`](release_track_data) | `ReleaseTrackData<Data>`: one value per track of a release, aligned to its tracklist by construction. |
| [`release_track_iterator`](release_track_iterator) | `ReleaseTrackIterator<Witness>`: a witness-gated hot potato that walks a release's tracklist, one typed call per track. |

## Economic principles

- **Compositions and recordings earn.** Releases route revenue to them and earn nothing themselves.
- **Revenue enters at the work that was consumed.** A whole-release sale enters through the release. A stream or single-track sale pays the recording.
- **A derivative work pays its sources on terms the source publishes.** Anyone may create the derivative. A recording shares revenue with its composition by giving it shares at the composition's published rate.
- **Payment never waits on authorization.** Authorization says what a source approved. It never blocks money owed to it.
- **The party granting a right stores it.** Each authorization is written by the work that grants it, and no one else can.
- **Access never depends on spending.** A Record says which pressing and edition it is, not what it cost. Nothing gates on the price paid; a tier is its own pressing or edition.
- **Shares are BPS.**

## Extensions, Actions, and Plugins

- **Extension**: a persistent, namespaced data slice attached to a work or a `Party` as a dynamic field. Each package owns its own key, writes go through the object's cap-gated `uid_mut`, and reads are permissionless. Extensions do not custody capabilities, automate administrative authority, or route economic value.
- **Action**: public business logic that accepts the raw capability and returns caller-controlled assets for composition in the same PTB. Actions define no plugin witnesses, installation records, recipient policy, or capability custody. The caller supplies the capability however it holds it.
- **Plugin**: installed, permissionless automation: a separate entry-only package that calls an Action rather than reimplementing it.

There is intentionally no Party wallet plugin. Every useful `party_wallet` operation returns an object or `Balance` controlled by the caller, so permissionless automation would create an extraction path rather than a safe crank.

- Never send the sole matching `PartyAdminCap` to its own Party inbox: receiving from that inbox requires the same cap, creating a circular authorization lock.
- `party_wallet` can receive only `key + store` objects. Objects without `store` sent to the Party address are unrecoverable through this API.

Every state change emits an event that carries everything an indexer needs; each package README lists its events. Stored URLs are untrusted input: frontends must sanitize them before rendering.

## Using a package

Depend on one package by its directory, pinned to an exact commit:

```toml
release_license = { git = "https://github.com/misofm/framework.git", subdir = "release_license", rev = "<commit>" }
```

Packages in this repository depend on each other by local path, for example `credit = { local = "../credit" }`. Dependencies outside it are pinned to full 40-character commit SHAs.

Every package is released by publishing a fresh package identity and making it immutable; none is upgraded in place. A retained `Published.toml` records a prior generation and may not match pending source.

## Build and test

[`functional_checks`](functional_checks) contains five cross-package tests. Run
`sui move test -e testnet` in that directory. It has no production modules and
should be excluded from publication.

```sh
cd <package>
sui move build
sui move test
```

Contributor rules are in [AGENTS.md](AGENTS.md).

## License

[Functional Source License 1.1, ALv2 Future License](./LICENSE.md) (FSL-1.1-ALv2). Any use except a Competing Use is permitted, and each version becomes Apache-2.0 two years after its release.

The exception is [`enclave`](enclave), which is Apache-2.0 (see its `LICENSE.md`).
