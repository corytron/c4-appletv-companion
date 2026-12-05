# SRP-6a and leading zero bytes: what Apple hashes, and what our client should do

Research note for issue #24. Question: Apple's HAP/Companion pair-setup is SRP-6a over RFC 5054's 3072-bit group with SHA-512, so every group element is "384 bytes" only until it starts with a 0x00 byte (about 1 time in 256 for each of A, B and S). When that happens, does Apple's side hash the value padded to 384 bytes (RFC 5054's `PAD()`) or at minimal length, in `u` and in `M1`? How does the Apple TV put B into TLV type 3? And what should our Lua client (`src/appletv_companion/atv/srp.lua`) do?

Marks: **[V]** verified at the cited source (file and function, at the version or commit given in Sources); **[M]** run on this VM; **[I]** inferred. Apple's corecrypto is published under an internal-use licence: it was read for behaviour, is cited by file and function, and nothing of it is copied here. Nothing was sent to the Apple TV for this note.

## 1. Short answer

| Where | Apple's side | Strength |
|---|---|---|
| `u = H(A ‖ B)` | **padded**: both to 384 bytes | [I], strong: Apple's own HomeKit ADK [V], corecrypto's coupling of `u` with `k` [V code, I deduction], every maintained library in §5 [V] |
| `M1 = H(… ‖ A ‖ B ‖ K)` | **minimal length**: leading zeros of A and B skipped | [I], strong: Apple's HomeKit ADK [V], corecrypto's coupling of A and B with the one-byte `g` [V code, I deduction], every client that talks to an Apple server (pyatv, OwnTone's pair_ap, go-ios, pymobiledevice3) [V]. Never observed on an Apple TV. |
| `K = H(S)` | **unsettled**: the ADK skips S's leading zeros, corecrypto (configured as HAP needs) would hash S padded | our client avoids the case (§7a) |
| B on the wire (M2, TLV 3) | **unknown for the Apple TV**: the ADK strips leading zeros; corecrypto hands out 384-byte buffers | accept 1 to 384 bytes |
| A on the wire (M3, TLV 3) | Apple accepts a short A and zero-extends it (ADK [V]); pyatv sends a 383-byte A 1 time in 256 [V] | we send 384 bytes with a non-zero top byte, which every reading accepts |

Recommendation (§7): keep redrawing `a` until A and S have a non-zero top byte; keep `PAD(B)` in `u`; **hash B in M1 at minimal length** (today: as received), which makes the client equal to pyatv byte for byte in every case; no retry with the other convention.

## 2. Where the question bites

A value can be shorter than 384 bytes wherever it is a group element: A (client's choice), B (the box's choice), S (both). The salt is 16 random bytes and can start with 0x00 as well. The constants cannot: N starts with `FF`, and `H(N) xor H(g)` and `H("Pair-Setup")` start with `b3` and `cd` (research [`companion-protocol.md`](companion-protocol.md) §5.2).

The places where a leading zero changes bytes: the TLV encoding of A (M3) and B (M2); `u`; `K = H(S)`; `M1`; `M2 = H(A ‖ M1 ‖ K)`; `x = H(s ‖ H(I ‖ ":" ‖ P))` (salt).

Our client today [V `srp.lua` `Client:slice`]: draws a 32-byte `a` again while A or S has a zero top byte (at most 16 draws; each fails with probability about 1/128); sends A as its 384 bytes; `u = H(A ‖ PAD(B))`; `K = H(S)` over 384 bytes; `M1` hashes B **exactly as received**; salt as received in `x` and `M1`.

## 3. srptools (pyatv's SRP), exactly where

pyatv 0.18.0 runs srptools 1.0.1 (`.venv`, read in place) [V `pyatv/auth/hap_srp.py` `SRPAuthHandler.step1`, `step2`].

| Value | srptools 1.0.1 | Encoding |
|---|---|---|
| any integer argument to `hash()` | `context.py` `SRPContext.hash` (line 73), `utils.py` `int_to_bytes`/`hex_from` | **minimal**, big-endian (`'%x'`, made even-length) |
| `PAD(x)` | `context.py` `SRPContext.pad` (line 64) | left-padded to `len(int_to_bytes(N))` = 384 |
| `k` | `SRPContext.__init__` | `H(N ‖ PAD(g))` |
| `u` | `context.py` `get_common_secret` (line 120) | `H(PAD(A) ‖ PAD(B))`: **padded** |
| `K` | `context.py` `get_common_session_key` (line 143) | `H(S)` with S an int: **S minimal**; K kept as the 64 digest bytes |
| `x` | `context.py` `get_common_password_hash` (line 193) | salt as the bytes `common.py` `init_base` unhexlified: **as received** |
| `M1` | `context.py` `get_common_session_key_proof` (line 213) | `H(N)^H(g)` and `H(I)` as ints (**minimal**), salt bytes **as received**, A and B ints: **minimal** |
| `M2` | `context.py` `get_common_session_key_proof_hash` (line 234) | A int: **minimal** |

On pyatv's side [V `hap_srp.py` `step2`]: the received B is hexlified and turned into an integer by srptools (`common.py` `init_common_secret`), so **a leading 00 on the wire is lost**: B is padded in `u` and minimal in `M1` whatever length the box sent. A goes out as `unhexlify(session.public)`, i.e. **minimal length** (383 bytes when A < 2^3064).

srptools 2.0.0 (2026-10-26) keeps all of this: same `pad`, `get_common_secret`, `get_common_session_key`, `get_common_session_key_proof` in `src/srptools/context.py` on master [V]; its changelog lists no change to hashing [V `CHANGELOG.md`]. pymobiledevice3 replaced srptools in October 2026 with its own `remote/srp.py`, whose docstring says it reproduces srptools 1.0.1 because devices always accepted that [V].

[M] `tests/fixtures/crypto_srp_vectors.py`, re-run here with pyatv 0.18.0 and srptools 1.0.1, passes its assertions and reproduces `tests/fixtures/crypto_srp.lua` byte for byte. One of the assertions is that pyatv, fed a 384-byte B whose first byte is 00, produces the M1 of a minimal (383-byte) B (`low_B.M1_minimal`).

## 4. Apple's own code

### 4.1 HomeKit ADK (Apple's accessory side of the same pair-setup)

`apple/HomeKitADK` (Apache-2.0, archived; last commit 2021-09-05) is Apple's reference accessory server, paired by iOS. Both crypto back ends do the same: `PAL/Crypto/OpenSSL/HAPOpenSSL.c` and `PAL/Crypto/MbedTLS/HAPMbedTLS.c` [V].

| Step | ADK | Function |
|---|---|---|
| B in M2 | 384-byte buffer, **leading zeros skipped** before the TLV is written | `HAP/HAPPairingPairSetup.c`, the M2 writer (`kTLVType_PublicKey`) [V] |
| A in M3 | any length up to 384 accepted, zero-extended to 384 | `HAPPairingPairSetup.c`, the M3 reader [V] |
| `u` | `H(A ‖ B)`, both **384 bytes** | `HAP_srp_scrambling_parameter` [V] |
| `K` | `H(S)` with **S's leading zeros skipped** | `HAP_srp_session_key` (`Count_Leading_Zeroes`) [V] |
| `M1` | `H(N)` over 384 bytes, `H(g)` over **one** byte, `H(I)` 64 bytes, salt 16 bytes, **A and B with leading zeros skipped**, K 64 bytes | `HAP_srp_proof_m1` [V] |
| `M2` | `H(A ‖ M1 ‖ K)` with A **384 bytes** | `HAP_srp_proof_m2` [V] |
| wrong proof | counted toward a persistent limit of 100 attempts (`MaxTries`) | `HAPPairingPairSetup.c`, M4 [V] |

So in Apple's accessory code the B that goes on the wire is the B that goes into M1, both stripped; A is expected possibly short and is stripped in M1. The ADK is not the Apple TV's code; it is the closest published evidence of the convention Apple's iOS client is built against [I].

### 4.2 corecrypto `ccsrp`

`apple/corecrypto` (2026/05 release on GitHub) has a general SRP with option bits [V `ccsrp/corecrypto/ccsrp.h`]:

- One flag, `CCSRP_OPTION_PAD_SKIP_ZEROES_k_U_X`, decides for `k`, `u` and `K = H(S)` together whether leading zeros are hashed [V `ccsrp/src/ccsrp.c` `ccsrp_generate_k_ws`, `ccsrp_generate_u_ws`; `ccsrp_generate_K_from_S.c` `ccsrp_generate_K_from_S_ws`; `ccsrp_digest.c` `ccsrp_digest_ccn_ws`].
- Another, `CCSRP_OPTION_PAD_SKIP_ZEROES_TOKEN`, decides for `N`, `g`, `A` and `B` inside `M`, and for A inside `H(A ‖ M ‖ K)`, together [V `ccsrp_generate_M.c` `ccsrp_generate_M_ws`, `ccsrp_generate_H_AMK.c` `ccsrp_generate_H_AMK_ws`]. The header explains this flag as compatibility with an older Apple SRP implementation it calls AppleSRP [V `ccsrp.h`, paraphrased].
- Public values cross the API as fixed 384-byte buffers: `ccsrp_client_start_authentication` and `ccsrp_server_generate_public_key` write padded values, and `ccsrp_client_process_challenge` reads B as exactly that many bytes [V `ccsrp_internal.h` `ccsrp_export_ccn`, `ccsrp_import_ccn`; `ccsrp_client.c`, `ccsrp_server.c`]. Whether a short value is stripped on the wire is the caller's business.

Deduction, if the Apple TV's pairing code (CoreUtils, not public) uses `ccsrp` [I]: HAP's `k` is `H(N ‖ PAD(g))` (every interoperating client uses it [V]), so the `k_U_X` flag is off, so `u` is padded, and `K = H(S)` hashes S **padded**. HAP's `M1` uses `H(g)` over the single byte `05` (srptools, the ADK, HAP-python, pair_ap, go-ios [V]), so the `TOKEN` flag is on, so A and B are **stripped** in M1 and A is stripped in M2. If it does not use `ccsrp`, the `TOKEN` flag's own description says the AppleSRP convention strips A and B in M and HAMK.

### 4.3 What the two Apple sources say together

Agree: `u` padded; `M1` with A and B at minimal length; `g` as one byte in `M1`. Disagree: `K` (ADK strips S; `ccsrp` as configured for HAP pads it) and A in `M2` (ADK pads; `ccsrp` strips). Our client sidesteps both disagreements (§7a).

## 5. Implementations that interoperate with Apple, side by side

"pad" = 384 bytes, "min" = leading zeros skipped, "recv" = the bytes as they came off the wire.

| Implementation | Role and Apple peer | B on wire | `u` | M1: A | M1: B | K from S | M2: A | Source [V] |
|---|---|---|---|---|---|---|---|---|
| Apple HomeKit ADK | accessory, paired by iOS | min | pad | min | min | min | pad | §4.1 |
| pyatv 0.18.0 + srptools 1.0.1 | client of the Apple TV (Companion; AirPlay HAP, transient pair-setup on every AirPlay connect without credentials) | any | pad | min | min | min | min | §3; `pyatv/protocols/airplay/auth/hap_transient.py` |
| pair_ap (OwnTone client; shairport-sync server) | client of Apple TVs and HomePods; server for iOS/macOS | min (server) | pad (since 2021-12-04) | min | min | min | min | `pair_homekit.c` `calculate_M`, `calculate_H_AMK`, `srp_user_process_challenge`; `pair.c` `H_nn_pad`, `update_hash_n`, `hash_num` |
| go-ios (tadglines `crypto/srp`) | client of an iPhone's own pair-setup (iOS 17+ tunnel) | any | pad | min | min | min | min | `ios/tunnel/srp.go`; `crypto/srp/srp.go` `compute_u`, `ComputeKey`, `computeClientAuthenticator` |
| pymobiledevice3 `remote/srp.py` | client of an iPhone | any | pad | min | min | min | min | `SrpClient.process`, `_session_key_proof` |
| aiohomekit main (after #628) | client of HomeKit accessories (not Apple's) | any | pad | pad | pad | pad | pad | `aiohomekit/crypto/srp.py` `SrpClient.set_server_public_key`, `get_proof_bytes`, `get_shared_secret_bytes` |
| aiohomekit 2022–2026-11 (#150 to #628) | same | any | A pad, B recv | pad | recv | pad | pad | PR #628 diff |
| homekit_python master (SRP unchanged since 2020) | client of accessories | any | **min** (unpadded) | min | min | min, and K itself min | min | `homekit/crypto/srp.py` `_calculate_u`, `get_proof` |
| HAP-python 5.2.0 | accessory, paired by iOS (Home Assistant's HomeKit Bridge) | min | pad | recv | min | min, and K itself min | recv | `pyhap/hsrp.py` `Server.set_A`, `_get_M`, `_get_K`; `pyhap/hap_handler.py` `_pairing_one` |
| HAP-NodeJS 2.3.1 + fast-srp-hap 2.0.5 | accessory, paired by iOS (Homebridge) | **pad** | pad | recv | **pad** | **pad** | recv | `src/srp.ts` `getB`, `getu`, `server_getS`, `getK`, `getM1`, `Server.setA`; `src/lib/HAPServer.ts` M2 |
| Bouke/SRP 3.2 (Bouke/HAP, Swift) | accessory, paired by iOS | min | pad | recv | min | min | recv | `Sources/Server.swift` `verifySession`, `publicKey`; `Sources/SRP.swift` |

What the table shows:

1. **`u` is padded everywhere** except homekit_python, an old library whose successor aiohomekit fixed exactly this in 2022 (#150). pair_ap fixed the same mistake for a short A in 2021 (§6).
2. **Every server hashes B in M1 exactly as it put B on the wire**: stripped and stripped (ADK, HAP-python, Bouke, pair_ap), or padded and padded (fast-srp-hap). An iOS client that hashes B as received works with all of them; one that strips breaks HAP-NodeJS 1 time in 256; one that pads breaks the ADK, HAP-python and Bouke 1 time in 256 [I].
3. **For S the servers split** (ADK, HAP-python, Bouke, pair_ap strip; fast-srp-hap pads) and S never crosses the wire, so whatever iOS does, one group disagrees with it 1 time in 256 [I, arithmetic]. "Interoperates with Apple devices" therefore does not settle a 1-in-256 case: at least one mainstream library fails silently that often against iOS today, and nobody has filed it.
4. **Every client that talks to an Apple server strips B in M1**, whatever length arrived, and strips S in K (pyatv, pair_ap, go-ios, pymobiledevice3).

## 6. Bug reports and fixes about 1-in-256 failures

- **pair_ap** commit `d44f09a` (2021-12-04), "Fix SRP padding so A and B are padded if shorter than N": `u` hashed A at minimal length before [V]. OwnTone took it as pair_ap 0.11 (owntone-server PR #1363, 2021-12-05: "some randomized values of SRP 'a' are short enough that they require padding") [V]; pair_ap added a `DEBUG_SHORT_A` switch forcing a 383-byte A on 2021-12-07 [V `542f754`]. Which device showed it is not stated; OwnTone's peers are AirPlay 2 receivers, Apple's among them [I]. No later pair_ap commit touches its SRP hashing, and it still strips B and S [V commit list].
- **aiohomekit** PR #150 (2022-08-13): a LIFX Beam sends an all-zero salt; the refactor padded salt, A and S "to avoid the risk of random pairing failures when there are leading zeros in the key or salt" [V].
- **aiohomekit** PR #628 (2026-11-06): a CI flake of about 1 in 256 with aiohomekit's **own test accessory**, which sent a stripped B; the fix pads B in `u` and in `M1` [V]. Not observed against a real accessory, and its `M1` choice is the opposite of Apple's ADK (§4.1), so against an ADK accessory it trades a `u` mismatch for an `M1` mismatch when B is short [I]. It also makes the "aiohomekit hashes B exactly as received" line of [`companion-protocol.md`](companion-protocol.md) §5.2 out of date.
- **srptools** #2 and #4 (2017, against Bouke's Swift SRP): leading zeros lost in `M` inside `H(A ‖ M ‖ K)` and in the salt; fixed in 0.1.1/0.2.0. #7 (2020): the inner hash of `x` with a leading zero; fixed in 1.0.1 [V].
- **pyatv**: no issue reports an intermittent pair-setup failure from leading zeros (searched "leading zero", "srp", "pairing intermittent", "AuthenticationError"); the "leading zero" hits are all PINs such as 0123 (#163, #164, #299, #307) [V]. **HAP-python, HAP-NodeJS, fast-srp**: none found [V].
- Absence of reports proves little: a mismatch looks like a wrong PIN (M4 `Error = Authentication`) once in 256 pairings and goes away on the next try [I].

## 7. Recommendation for our client

### (a) A: keep redrawing `a`

Keep what `srp.lua` does: draw `a` again until A ≥ 2^3064 **and** S ≥ 2^3064, and send A as its 384 bytes. With a full-length A, "padded", "minimal" and "as sent" are the same bytes in `u`, `M1` and `M2`, which removes the ADK/`ccsrp` disagreement on A in `M2` (§4.3); with a full-length S, it removes the disagreement on `K` (ADK strips, `ccsrp` pads, §4.3; servers split, §5 point 3). Cost: about 1 extra draw in 128 pairings (two more modexps, about 90 ms on the controller). The rejection only reveals that A's top byte is non-zero, which A shows anyway [I].

### (b) B: pad in `u`, strip in `M1`

`u`: keep `H(A ‖ PAD(B))`; every source agrees (§1, §5 point 1).

`M1`: **change from "as received" to minimal length** (`minimal(self._b)` in `Client:slice`). The four things the Apple TV might do, against our three choices:

| Apple TV sends B | Apple TV hashes B in M1 | as received (today) | stripped (proposed) | padded |
|---|---|---|---|---|
| stripped | stripped (ADK) | ok | ok | fails |
| padded, with 00 | stripped (`ccsrp`, AppleSRP) | **fails** | ok | fails |
| padded, with 00 | padded (fast-srp-hap style) | ok | **fails** | ok |
| stripped | padded | fails | fails | ok |

The second row is what Apple's code points to whenever the box pads (§4.2); the third has no Apple source behind it, only fast-srp-hap and aiohomekit's #628. Stripping ties or wins everywhere the Apple evidence reaches, and it makes our client equal to pyatv byte for byte in every case, since A and S are full length (the project's rule: verify against pyatv's source). The fixture already holds pyatv's values for a short B (`low_B.M1_minimal`, `low_B.M2_minimal`); the spec would expect them for both the 384-byte and the 383-byte form of that B. Keep accepting a B of 1 to 384 bytes, refusing 0 mod N. Keep the salt exactly as received (16 bytes) in `x` and `M1`, as the ADK and srptools do. The header comment of `srp.lua` ("B hashed as received, as a padding implementation does") and §5.2 of the protocol research would change with it.

### (c) A fallback retry with the other convention: not worth it

- M3 is single-shot. After an M4 error the box ends that pair-setup, and a wrong proof counts toward the box's failed-attempt limit (100 in the ADK [V]; the Apple TV's own limit and backoff are not known [I]).
- A retry is a new pair-setup: new B (short again only 1 time in 256) and a new PIN on the TV. The other convention cannot be retried against the same B, and the plain retry already succeeds 255 times in 256.
- What is worth doing: when M4 says `Authentication` and the B of that attempt was shorter than 384 bytes after stripping, tell the owner to try once more (a new PIN) instead of "wrong PIN", and log B's wire length; that is a few lines and costs nothing in the common case.
- Optional, only after a one-step hardware check: when M2 brings a short B, drop that attempt and send a fresh M1 **before** asking the owner for the PIN; then A, B and S are all full length at M3 and every convention gives the same bytes. The short-B path itself cannot be tested (B is the box's choice); a test could only show that the box takes a restart after M2 without a lockout and shows a new PIN. Learning the box's wire format for B directly would take about 256 M1s, each popping a PIN on the TV: not worth it.

## Sources

Local (read in place):
- pyatv 0.18.0, `local/ref/pyatv/pyatv/auth/hap_srp.py`, `protocols/airplay/auth/hap_transient.py`, `protocols/companion/server_auth.py`.
- srptools 1.0.1, `.venv/lib/python3.14/site-packages/srptools/context.py`, `common.py`, `utils.py`.
- `src/appletv_companion/atv/srp.lua`, `tests/fixtures/crypto_srp_vectors.py`, `tests/fixtures/crypto_srp.lua`.

GitHub (commit read):
- Apple HomeKit ADK @ `fb201f98f5fdc7fef6a455054f08b59cca5d1ec8`: https://github.com/apple/HomeKitADK/blob/fb201f98f5fdc7fef6a455054f08b59cca5d1ec8/PAL/Crypto/OpenSSL/HAPOpenSSL.c, `PAL/Crypto/MbedTLS/HAPMbedTLS.c`, `HAP/HAPPairingPairSetup.c`.
- Apple corecrypto @ `9612a959abb6eac0aac3ee6a7245c46365c9d81b` (internal-use licence; not quoted): https://github.com/apple/corecrypto/tree/9612a959abb6eac0aac3ee6a7245c46365c9d81b/ccsrp
- srptools master @ `a68bf1e54974eab767c42fb112e823158446affa`: https://github.com/idlesign/srptools/blob/a68bf1e54974eab767c42fb112e823158446affa/src/srptools/context.py; issues https://github.com/idlesign/srptools/issues/2, /issues/4, /pull/7.
- pair_ap @ `77b29bd726b34466ecbbafad000faf52d928c255`: https://github.com/ejurgensen/pair_ap/blob/77b29bd726b34466ecbbafad000faf52d928c255/pair_homekit.c; fix https://github.com/ejurgensen/pair_ap/commit/d44f09a2d3; OwnTone https://github.com/owntone/owntone-server/pull/1363
- go-ios @ `ce32daee2115b3d25eebb1f23cfa892df0e82503`: https://github.com/danielpaulus/go-ios/blob/ce32daee2115b3d25eebb1f23cfa892df0e82503/ios/tunnel/srp.go; tadglines/go-pkgs @ `b983b20f54f9326ed81d8c49df591cd97c6500eb`: https://github.com/tadglines/go-pkgs/blob/b983b20f54f9326ed81d8c49df591cd97c6500eb/crypto/srp/srp.go
- pymobiledevice3 @ `a49b9e77707b5f47083b14c5f50c2b55b16b8240`: https://github.com/doronz88/pymobiledevice3/blob/a49b9e77707b5f47083b14c5f50c2b55b16b8240/pymobiledevice3/remote/srp.py
- aiohomekit main @ `4bba95dee41d23fbc9536b9e0ff52f36835ad8b0` (4.0.1): https://github.com/Jc2k/aiohomekit/blob/4bba95dee41d23fbc9536b9e0ff52f36835ad8b0/aiohomekit/crypto/srp.py; https://github.com/Jc2k/aiohomekit/pull/628, https://github.com/Jc2k/aiohomekit/pull/150
- homekit_python master @ `b7d9fe730159ec90bf7a82010150d38112d4b1fc`: https://github.com/jlusiardi/homekit_python/blob/b7d9fe730159ec90bf7a82010150d38112d4b1fc/homekit/crypto/srp.py
- HAP-python dev @ `478815bcc510670d2db9fcaf87846a4b0d59d27a` (5.2.0): https://github.com/ikalchev/HAP-python/blob/478815bcc510670d2db9fcaf87846a4b0d59d27a/pyhap/hsrp.py, `pyhap/hap_handler.py`, `pyhap/util.py`.
- fast-srp-hap @ `4dafa431c7541cf6884e152fc7f141270b1afba4` (2.0.5): https://github.com/homebridge/fast-srp/blob/4dafa431c7541cf6884e152fc7f141270b1afba4/src/srp.ts; HAP-NodeJS @ `fe8fbf41ec1cbab4a4b716d5c2ab87f2f65a4d3b` (2.3.1): https://github.com/homebridge/HAP-NodeJS/blob/fe8fbf41ec1cbab4a4b716d5c2ab87f2f65a4d3b/src/lib/HAPServer.ts
- Bouke/SRP @ `70375cb927142a656e1a24776dc3b2c3ae8ae4b3` (3.2.1), used by Bouke/HAP: https://github.com/Bouke/SRP/blob/70375cb927142a656e1a24776dc3b2c3ae8ae4b3/Sources/Server.swift
- pyatv issue searches: https://github.com/postlund/pyatv/issues?q=leading+zero
