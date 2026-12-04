# Crypto feasibility: HAP pairing and the Companion session on the controller

Research note for `docs/design.md` §3 item 2. Question: in the controller's Lua sandbox (OS 3.4.x in the house; must also run on OS 4.x), where does each primitive come from that HAP pair-setup, HAP pair-verify and the encrypted Companion session need? Answer per primitive in §8, probe list in §9.

Marks: **[V]** verified at the cited source; **[V-hw]** observed on the house controller (OS 3.4.x); **[M]** measured on this VM; **[I]** inferred, assumed or from secondary sources.

Citation shorthands:

- `API …` = `~/c4-tools/reference/docs-driverworks-api/source/includes/…`
- `FUND …` = `~/c4-tools/reference/docs-driverworks-fundamentals/source/includes/…`
- `pyatv …` = `local/ref/pyatv/pyatv/…` (MIT; read for behaviour, nothing copied)
- `lua-openssl@TAG src/…` = `https://github.com/zhaozg/lua-openssl/blob/TAG/src/…` (the upstream of Snap One's modified build)

Snap One documents are cited by path and paraphrased, never quoted.

## 1. What the protocol needs, and how often

The counts come from pyatv's pairing code. They set the cost budget.

| Phase | When | Operations | Source |
|---|---|---|---|
| Pair-setup | once, with the PIN on the TV | SRP-6a client over the 3072-bit group with SHA-512 (user `Pair-Setup`, password = PIN): three modexps. `A = g^a` has a 256-bit exponent, because pyatv passes the 32-byte Ed25519 seed as `a`. `v = g^x` has a 512-bit exponent. `S = (B − k·v)^(a + u·x)` has an exponent of about 1024 bits. About 10 SHA-512 hashes of values up to 384 bytes. 2 × HKDF-SHA512. Ed25519 keygen and sign (M5). Ed25519 verify of the device's M6 signature (pyatv leaves this as a TODO; we should verify it). 2 × ChaCha20-Poly1305 without AAD (nonces `PS-Msg05`, `PS-Msg06`). | [V] `pyatv auth/hap_srp.py` `step1`–`step4`; SRP formulas [V] srptools `src/srptools/context.py` (`get_common_secret`, `get_client_premaster_secret`, `get_common_session_key_proof`), BSD-3-Clause |
| Pair-verify | every (re)connect | X25519 keygen and shared secret. HKDF-SHA512 three times: the PV key, then `ClientEncrypt-main` and `ServerEncrypt-main` with an **empty salt**. Ed25519 verify of the device signature. Ed25519 sign of ours. 2 × ChaCha20-Poly1305 without AAD (`PV-Msg02`, `PV-Msg03`). | [V] `pyatv auth/hap_srp.py` `verify1`, `verify2`; `pyatv protocols/companion/auth.py` `CompanionPairVerifyProcedure`; `pyatv protocols/companion/protocol.py` (`SRP_SALT`, `SRP_OUTPUT_INFO`, `SRP_INPUT_INFO`, `_setup_encryption`) |
| Session | every frame, both ways | ChaCha20-Poly1305 **with AAD** = the 4-byte frame header (type byte plus 3-byte big-endian length, the length including the 16-byte tag). The frame types and protocol are in the Companion contract. | [V] `pyatv protocols/companion/connection.py` `send`, `data_received`, `enable_encryption` |
| Random | pair-setup / each connect | 32 B Ed25519 seed (once). 32 B X25519 ephemeral (each connect). SRP `a` (once). The pairing id is a UUID string. | [V] `pyatv auth/hap_srp.py` `initialize`, `SRPAuthHandler.__init__` |

**Nonce layouts (a correction to the brief).** There are two layouts, and they are not the same:

- **Pairing messages.** The 12-byte nonce is 4 zero bytes followed by the 8-byte ASCII label, e.g. `00000000` + `PS-Msg05`. [V] `pyatv support/chacha20.py` `_pad_nonce`, `Chacha20Cipher8byteNonce`; `hap_srp.py` `step3`.
- **Companion session.** The nonce is a 12-byte **little-endian** counter: the counter bytes come first and zeros follow. Each direction has its own counter, starting at 0. [V] `connection.py` `enable_encryption` builds `Chacha20Cipher(..., nonce_length=12)`; `chacha20.py` `out_nonce`.
- **Not used by Companion.** The "4 zero bytes + 8-byte counter" form belongs to HAP sessions (`pyatv auth/hap_session.py`).

**Time pressure.** pyatv waits 5 s for each auth exchange (`DEFAULT_TIMEOUT`, [V] `protocol.py`). How long the Apple TV waits for our M3 (pair-setup or pair-verify) is not documented [I]. This is a question for the 2026-12-05 prototype session (pyatv with a delay before M3), not a crypto probe.

**Two pyatv behaviours we should not copy:**

- pyatv reuses the long-term Ed25519 seed as the SRP ephemeral `a`. We use a fresh random `a` (RFC 5054 §3: at least 256 bits).
- pyatv skips the M6 signature check. We do the check.

## 2. The controller's Lua environment

- **Lua 5.1 everywhere.** With `<script … jit="1">` Director loads the driver under LuaJIT; without it, under PUC Lua. A syntax error under LuaJIT makes Director fall back to PUC [V] `FUND 7_driverworks_and_luajit/_1-OS3LUAJIT.md`. On the house controller, the Hue drivers (`jit="1"`) report `_VERSION = "Lua 5.1"` and `jit.version = "LuaJIT 2.1.1700206165"` [V-hw]. Those are the Hue dev loop's startup "sandbox" facts; the report format is in `~/projects/c4-hue-driver/docs/dev-loop.md`, and the values come from its gitignored reports. Whether the JIT compiler is switched on, or only the LuaJIT interpreter runs, is not known: probe P1.
- **`bit` exists, `bit32` does not.** Since OS 3, PUC Lua and LuaJIT both carry the same "bittop" (LuaBitOp) `bit` library, so results agree. Results are **signed** 32-bit, e.g. `bit.lshift(0xc0, 24)` is negative; normalize with `% 2^32` [V] `FUND 17_handling_binary_data/_1-OS3BINARYDATA.md`. The documented functions are `bnot, band, bor, bxor, lshift, rshift, arshift, mod` [V] `FUND 17_handling_binary_data/_2-USINGBITLIBRARY.md`. `bit` is a table on the house controller [V-hw]. That LuaBitOp's `rol`/`ror`/`tohex`/`tobit` are there too, and `mod` is not, is [I]: probe P1. `bit32` is not mentioned anywhere in the SDK [I].
- **No native code.** Snap One removed lua-openssl's engine arguments because native (C) code is not allowed for Lua drivers [V] `API 13.5_openssl/_0-Header.md`. Everything we add is Lua.
- **Long computations must be sliced.** Director serves driver timers and callbacks from its own loop. A repeating timer reports "skips" when Director was too busy [V] `API 34_timer/_1-SetTimer.md`. For one API, Director logs a warning when a driver takes more than a second [V] `API 23_notification/_2-GetNotificationAttachmentBytes.md`. Any job that runs longer than about 50 ms (SRP in pure Lua, pure-Lua Ed25519 under PUC) runs in slices through `C4:SetTimer` or `C4:CallAsync` [V] `API 9_helper/_4-CallAsync.md`. That neither may run in `OnDriverInit` is [V] `API 22_miscellaneous/_25.2-SafeUsageTable.md`. A safe slice length is [I].
- **The VM's `lua5.1` has no `bit` and no `openssl`** (`require` fails for both) [M]. busted specs will need a `bit` stand-in with LuaBitOp semantics (signed results) in the fake runtime, or LuaBitOp installed by the setup script. Otherwise the controller's code path goes untested.

## 3. The `C4:` encryption interface

| API | Since | What it gives us | Mark |
|---|---|---|---|
| `C4:GetSupportedDigests()` | 1.6.0 | A table keyed by digest name, each entry with `Size` | [V] `API 6_encryption/_8-GetSupportedDigests.md` |
| `C4:Hash(digest, data, opts)` | 1.6.0 | Any listed digest. Input and output encodings `NONE`/`HEX`/`BASE64` | [V] `API 6_encryption/_9-Hash.md` |
| `C4:HMAC(digest, key, data, opts)` | 1.6.0 | HMAC with any listed digest. Key, data and return encodings | [V] `API 6_encryption/_10-HMAC.md` |
| `C4:Sign(op, digest, key, data, opts)` | 3.1.0 | HMAC or RSA only. Its RSA digest list names `SHA512` | [V] `API 6_encryption/_13-Sign.md` |
| `C4:GetSupportedCiphers()` | 1.6.0 | A table keyed by cipher name, each entry with `BlockSize`, `KeyLength`, `IVLength` | [V] `API 6_encryption/_7-GetSupportedCiphers.md` |
| `C4:Encrypt / C4:Decrypt(cipher, key, iv, data, opts)` | 1.6.0 | A listed cipher. Short keys and IVs are padded, long ones rejected. **No AAD and no tag in or out.** OS 4.0.0 dropped the low-level AES/Blowfish/… functions (OpenSSL 3) | [V] `API 6_encryption/_2-Encrypt.md`, `_4-Decrypt.md`, `API 3_whats_new/_7-WhatsNewin400.md` |
| `C4:UUID("RANDOM")` | 3.3.0 | A v4 UUID from operating-system entropy (e.g. `/dev/urandom`) | [V] `API 9_helper/_19.5-uuid.md` |
| `C4:Encode / C4:Decode` | 1.6.0 | `HEX` and `BASE64` conversion | [V] `API 6_encryption/_1-Encode.md`, `_3-Decode.md` |
| `C4:GenerateCSR_ECC` | 3.1.2 | A CSR plus PEM keys for a named curve. No raw signing, no Ed25519 or X25519 named | [V] `API 6_encryption/_5-GenerateCSR_ECC.md` |

What this settles and what it leaves open:

- **SHA-512 and HMAC-SHA512** come from `C4:Hash` / `C4:HMAC` if `GetSupportedDigests()` lists `SHA512`.
  - That it does is [I]. The same OpenSSL behind `C4:Sign` takes `SHA512`. The digest table's exact key spelling is unknown. Probes P2–P4.
  - `C4:HMAC` with SHA256 passes RFC 4231 on the house controller [V-hw] (the Hue dev loop's `hmac: C4:HMAC` report; its self-test is described in `~/projects/c4-hue-driver/docs/dev-loop.md`, "Which HMAC").
- **Binary safety is not documented** [I]. Two open questions:
  - Whether `NONE`-encoded data or keys with `\0` bytes pass through intact. HAP hashes binary values (A, B, S, public keys).
  - Whether an **empty HMAC key** is accepted. HKDF's empty salt for the session keys needs one. `C4:Sign`'s HMAC refuses an empty key [V] `_13-Sign.md`.
  - Workarounds exist for both: `HEX` input encodings for binary data, and 64 zero bytes in place of the empty salt (HMAC pads short keys with zeros to the block size, so the two are the same). Probes P3–P5.
- **No AEAD through `C4:Encrypt`.** There is no option for AAD or the tag [V]. If `GetSupportedCiphers()` lists raw **ChaCha20** (OpenSSL's cipher takes a 16-byte IV: 4-byte little-endian block counter + 12-byte nonce), `C4:Encrypt` can produce the keystream natively and Poly1305 runs in Lua. That ChaCha20 is listed is [I]: probes P6–P7.
- **Nothing in `C4:` does Ed25519, X25519 or big-number arithmetic** [V by absence: `API 6_encryption/` lists every function].

## 4. lua-openssl (OS 3.4.1 and later)

**Availability.** `require 'openssl'` works from OS 3.4.1 [V] `API 3_whats_new/_9-WhatsNewin341.md`, `API 13.5_openssl/_0-Header.md`. Snap One's example uses `openssl.pkey` with `new`, `get_public`, `export`, `read` and `derive` [V] `API 13.5_openssl/_2-EXAMPLES.md`.

**What Snap One changed** [V] `API 13.5_openssl/_0-Header.md`:

- Removed modules: `dh`, `dsa`, `ec`, `rsa`, `ssl` and `srp`. Snap One names no replacement for `srp`.
- Removed functions: the socket methods of `bio`, and `engine` and `FIPS_mode` from the top-level module.
- Engine arguments removed from `evp_cipher`, `hmac.new`, `pkey.new`, `pkey:derive`.
- File operations are confined to directory aliases.

**What is not on that list.** The upstream modules `bn`, `cipher`, `digest`, `hmac`, `kdf`, `pkey`, `random` and (on OpenSSL 3 builds) `mac` are absent from Snap One's removal list, so they are presumably present [I]: probe P8.

**Which version ships is unknown.** Snap One does not state the lua-openssl or OpenSSL version. OS 3.4.1 came out in 2024 [I]. The OS 4.0.0 notes point to OpenSSL 3.0 for the cipher changes, which suggests OS 4.x links OpenSSL 3 [I]. Upstream's version string lags its tags: tag 0.9.0-0 still says 0.8.5 in `src/openssl.h`. So feature tests decide, not the version string.

The upstream features that matter, by the release that first has them. I read the source at each tag; the line is [V] for upstream and [I] for what Snap One ships.

| Need | Upstream API | First upstream release | Upstream source |
|---|---|---|---|
| Ed25519 sign and verify | `openssl.digest.signInit(nil, pkey)` then `ctx:sign(msg)`, and `openssl.digest.verifyInit(nil, pub)` then `ctx:verify(sig, msg)`. A `nil` digest is passed through to OpenSSL, and `sign`/`verify` are one-shot `EVP_DigestSign`/`EVP_DigestVerify`, compiled only against OpenSSL ≥ 1.1.1 | **0.8.5** (2023-08) | `lua-openssl@0.9.0-0 src/digest.c` (`openssl_signInit`, `openssl_oneshot_sign`, `openssl_oneshot_verify`) |
| Ed25519 / X25519 key import | `openssl.pkey.read(der, true, 'der')` on a PKCS#8 private key, or `(der, false, 'der')` on an SPKI public key. The generic `d2i_PrivateKey_bio`/`d2i_PUBKEY_bio`; PEM goes through `PEM_read_bio_PrivateKey`/`PUBKEY` | all | `lua-openssl@0.9.0-0 src/pkey.c` `openssl_pkey_read` |
| Public key from a private key | `pkey:get_public()` (a generic SPKI round trip) | all | `src/pkey.c` `openssl_pkey_get_public` |
| Raw key **export** | **None for these types.** `is_private` only knows RSA/DSA/DH/EC, so `export()` writes the *public* SPKI even for a private Ed25519/X25519 key. Fine for reading a public key (its last 32 bytes); a private key made by `keygen` can never be persisted. Generate the 32-byte seed ourselves and import it | all | `src/pkey.c` `openssl_pkey_is_private`, `openssl_pkey_export` |
| Ed25519 keygen | `openssl.pkey.ctx_new('ED25519'):keygen()` works, but is useless (no private export). `pkey.new` only accepts `rsa`/`dsa`/`dh`/`ec` | all | `src/pkey.c` `openssl_pkey_new`, `openssl_pkey_ctx_keygen` |
| Ed25519 via `pkey.sign`/`pkey.verify` | **Fails.** It always sets a digest (default sha256) and streams through `DigestSignUpdate`/`Final`, which pure EdDSA rejects. Fixed upstream only in 0.11.0 | 0.11.0 (2026-01) | `lua-openssl@0.9.0-0 src/pkey.c` `openssl_sign`; `@0.11.0 src/pkey.c` |
| X25519 shared secret | `pkey.derive(priv, peer)` refuses anything but DH/EC keys through an argument check until **0.11.0** | 0.11.0 (2026-01) | `lua-openssl@0.9.0-0 src/pkey.c` `openssl_derive`; `@master src/pkey/derive.c` |
| ChaCha20-Poly1305 without AAD | `cipher.encrypt_new('chacha20-poly1305', key, nonce12)`, then `:update(pt) .. :final()`, then `:ctrl(cipher.EVP_CTRL_GCM_GET_TAG, 16)`. Decrypt: `decrypt_new`, `:ctrl(cipher.EVP_CTRL_GCM_SET_TAG, tag)`, `:update(ct) .. :final()` (a bad tag makes `final` fail) | all | `src/cipher.c` (`openssl_cipher_ctx_ctrl`, `evp_ctrls_code`) |
| AEAD **with AAD** | `ctx:update(aad, true)` (passes a NULL output buffer to OpenSSL). Before 0.9.2, `update` always passes an output buffer, so AAD cannot be supplied at all | **0.9.2** (2025-03) | `lua-openssl@0.9.0-0` vs `@0.9.2-2 src/cipher.c` `openssl_evp_cipher_update` |
| Raw ChaCha20 | `cipher.encrypt('chacha20', data, key, iv16)` | all | `src/cipher.c` `openssl_evp_encrypt` |
| Big numbers | `openssl.bn`: `powmod`, `mulmod`, `sqrmod`, `invmod`, `submod`, `text` (from big-endian bytes), `tohex`, `isone`, and so on. Numbers enter as decimal strings or `"X"`+hex | all | `lua-openssl@0.9.0-0 src/lbn.c` |
| Random bytes | `openssl.random(n)` = `RAND_bytes` | all | `src/openssl.c` `openssl_random_bytes` |
| SHA-512, HMAC | `openssl.digest.digest('sha512', msg, true)`, `openssl.hmac.hmac('sha512', msg, key, true)` | all | `src/digest.c`, `src/hmac.c` |
| Poly1305 as a MAC | `openssl.mac` (EVP_MAC), registered only in OpenSSL-3 builds | OpenSSL ≥ 3 | `src/openssl.c` |

**Two gotchas.**

- `ctx:verify` on a digest context returns **no value** (not `false`) when the signature is wrong. The C function returns OpenSSL's result as its count of Lua results [V] `src/digest.c` `openssl_oneshot_verify`. Treat anything but `true` as failure.
- The documented `pkey.derive` example is for EC keys. Its curve 25519 sibling is exactly the case the argument check rejects.

**Likely outcome on OS 3.4.x** [I, to be probed]. The library is probably upstream 0.8.5–0.9.1. That gives native Ed25519 (via `digest`), native AEAD without AAD, raw ChaCha20, `bn` and `random`. It does **not** give an X25519 shared secret, AEAD with AAD, or SRP.

## 5. Key wrappers for raw 32-byte keys

lua-openssl has no raw-key constructor before 0.11, so raw keys go in wrapped in fixed DER prefixes (RFC 8410). These prefixes were checked against Python `cryptography` 46.0.5 [M]:

| Key | DER = prefix ‖ 32 raw bytes |
|---|---|
| Ed25519 private (PKCS#8) | `302e020100300506032b657004220420` ‖ seed |
| Ed25519 public (SPKI) | `302a300506032b6570032100` ‖ public key |
| X25519 private (PKCS#8) | `302e020100300506032b656e04220420` ‖ scalar |
| X25519 public (SPKI) | `302a300506032b656e032100` ‖ public key |

To read a key back out, take the last 32 bytes of `get_public():export('der')`. This also gives a native "public key from seed": X25519 keygen without Lua arithmetic, and the Ed25519 public key.

## 6. Pure Lua: measured cost on this VM

Throwaway benchmarks were written fresh for this note (`/tmp/claude-1000/appletv-crypto/bench/`, not kept). They ran under PUC Lua 5.1.5 on this VM (Intel Xeon w5-3435X, one core). They use **no bit library**, because the VM's `lua5.1` has none. Every result matched Python `cryptography` / `pow()` on random inputs [M]:

| Benchmark | Method | Time on the VM [M] |
|---|---|---|
| 3072-bit Montgomery multiply | 140 limbs of 22 bits (each product < 2^44, a whole column sum < 2^53 with no carries in the inner loop), product-scanning Montgomery, R = 2^3080 > 4N, so there is no final subtraction between steps | **1.0 ms** |
| SRP-shaped workload: 5^e mod N for e of 256 + 512 + 1024 bits | 4-bit fixed window, 2257 multiplies in all | **2.25 s** |
| One modexp with a 3072-bit exponent (not needed) | same, 3799 multiplies | 3.7 s |
| GF(2^255−19) multiply | 16 limbs of 16 bits (the TweetNaCl layout), double arithmetic | 12–13 µs |
| X25519, one scalar multiplication | Montgomery ladder, 255 steps + inversion | **40–47 ms** |
| Ed25519 scalar × B | TweetNaCl-style unified addition, 2 × 256 additions. This is the cost of a signature (plus hashing) and of a keygen | **71–73 ms** |
| Ed25519 verify | not run. Estimated as 2 scalar multiplications + decompression | ≈ 150 ms (est.) |
| ChaCha20, one 64-byte block | XOR through an 8-bit table (no `bit`) | 85–108 µs |
| Poly1305 over 1 KiB | 8 limbs of 17 bits, 2^136 ≡ 320 (mod p) | 0.31 ms |
| ChaCha20-Poly1305 seal, 200 B + 4 B AAD | the two above, RFC 8439 construction | **0.57 ms** (1000 B: 2.0 ms) |
| Calibration loop `calib(20000)` (probe P15) | 16×16 multiply-accumulate with reduction, checksum 102607 | 190–205 ms |

**Totals with every primitive in Lua, on the VM:**

- Pair-verify: 2 × X25519 + Ed25519 verify + Ed25519 sign ≈ **0.31 s**.
- Pair-setup: SRP + Ed25519 keygen, sign and verify ≈ **2.6 s**. The SRP work left after the PIN is entered is ≈ 1.9 s, because `A = g^a` can be computed before the PIN appears.

**Scaling to the controller** [I]. The house controller's CPU is not recorded here. Control4 controllers use embedded ARM or low-power x86 SoCs. For interpreted Lua I assume a core 5–10× slower than this VM's. LuaJIT with the JIT on is usually 5–20× faster than PUC on loops like these. With the interpreter alone, it is about 2–4× faster. Probes P1 (`jit.status`) and P15 (calibration) replace these guesses with numbers.

| Workload | Controller, PUC (×5–10) | Controller, LuaJIT JIT (÷5–20 of that) |
|---|---|---|
| Pair-verify, all Lua | 1.5–3.1 s | 0.08–0.6 s |
| Pair-verify with native Ed25519 (2 × X25519 left in Lua) | 0.4–0.85 s | 20–170 ms |
| … and native X25519 keygen (one X25519 left) | 0.2–0.45 s | 10–90 ms |
| SRP, all Lua (after the PIN) | 11–23 s (9.5–19 s) | 0.6–4.5 s |
| SRP with `openssl.bn` | milliseconds [I] | milliseconds |
| One 200-byte session frame, all Lua (no `bit`) | 3–6 ms | ≤ 1.2 ms |

Headroom that has not been taken:

- Squaring with the symmetric terms halved saves about 25% of SRP.
- A wider-limb field representation saves 2× or more on the curve. ccryptolib uses 12 limbs of 2^21.25 instead of 256 products per multiply.
- `bit` makes ChaCha20 several times faster.
- Fixed-base tables speed up signing, and joint scalar multiplication speeds up verification.

None of this is needed to make the design feasible [I].

**Constant time.** Lua cannot promise it; table lookups and branches leak timing. The secrets are the long-term Ed25519 key and the per-connection X25519 and SRP scalars, and the attacker would be on the home LAN timing a busy controller. Low risk, accepted [I]. Even so: use arithmetic conditional swaps rather than `if bit then swap`, and never branch on secret bits on purpose.

## 7. Licences and sources for our own code

The owner's rule: we write our own Lua and credit what we read in `NOTICE` (CLAUDE.md, "Licensing").

| Source | Licence | Use |
|---|---|---|
| RFC 7748 (X25519), RFC 8032 (Ed25519), RFC 8439 (ChaCha20-Poly1305), RFC 5869 (HKDF), RFC 2104 (HMAC), RFC 5054 (SRP-6a, groups), FIPS 180-4 (SHA-512), RFC 8410 (key DER) | IETF Trust / public | The specifications, the test vectors for the self-tests and the KATs below |
| TweetNaCl (Bernstein et al.) | public domain | Field layout and ladder/Edwards formulas; the benchmark followed its structure |
| ccryptolib (`migeyel/ccryptolib`) | MIT [V] GitHub licence field | A double-only Lua design for X25519, Ed25519, ChaCha20, Poly1305, SHA-512 (written for CC:Tweaked's Lua with `bit32`, so not drop-in); the best reference for a fast field |
| pure_lua_SHA (`Egor-Skriptunoff/pure_lua_SHA`) | MIT [V] | SHA-512 on Lua 5.1/LuaJIT with `bit`; reference for the fallback only |
| plc (`philanc/plc`) | MIT [V] | Lua 5.3 and up only (native integer and bit operators) [V] its README; reference for algorithms, not code |
| lua-bint (`edubart/lua-bint`) | MIT [V] | Lua 5.3 and up; not usable on 5.1 |
| srptools (`idlesign/srptools`) | BSD-3-Clause [V] | Exactly the SRP formulas pyatv relies on (padding of A, B and g) |
| pyatv | MIT [V] | Message flow, labels, nonces |
| lua-openssl | upstream licence; ships in the controller OS | Called, never vendored |

## 8. Recommendation per primitive

Build one `crypto` facade with interchangeable back ends. At driver start, every back end must pass its known-answer test (the vectors in §9) before it is used, and the choice is logged (the Hue dev loop does the same for its HMAC: `~/projects/c4-hue-driver/src/common/devloop.lua`). The pure-Lua back end is always shipped: it is the fallback on the controller and the only back end in busted on the VM.

| Primitive | First choice | Fallback | Verdict |
|---|---|---|---|
| **SHA-512** | `C4:Hash('SHA512', …)`; binary inputs `HEX`-encoded unless P3 shows `NONE` is binary-safe | `openssl.digest.digest('sha512', m, true)`, then pure Lua (with `bit` if present, else arithmetic) | Native, almost certainly [I → P2, P3] |
| **HMAC-SHA512** | `C4:HMAC('SHA512', …)`, `HEX` key and data | `openssl.hmac.hmac`, then Lua over our SHA-512 | Native [I → P4] |
| **HKDF-SHA512** | Our Lua, RFC 5869: extract plus one expand block, since L = 32 ≤ 64 (two HMAC calls). Empty salt → 64 zero bytes if `C4:HMAC` refuses `''` | — | Lua over native HMAC [V design; P5] |
| **SRP-6a 3072/SHA-512** | Our Lua protocol (lua-openssl `srp` is removed [V]). Modexp through `openssl.bn.powmod` | Pure-Lua Montgomery (22-bit limbs), run in timer slices of ≤ 50 ms. Compute `A = g^a` as soon as pairing starts, before the PIN | Feasible both ways; native `bn` makes it instant [I → P9]; pure Lua is seconds under LuaJIT and tens of seconds under PUC |
| **Big-number modexp** | `openssl.bn` | Pure Lua (§6) | as SRP |
| **Ed25519 sign / verify** | `openssl.digest.signInit(nil, k):sign(m)` / `verifyInit(nil, pub):verify(sig, m)`, with keys imported through the §5 PKCS#8/SPKI wrappers | Pure Lua (ours; TweetNaCl structure or a 12-limb field), scalar arithmetic mod L in Lua, SHA-512 native | Native likely on 3.4.x [I → P10]; Lua fallback acceptable |
| **Ed25519 keygen** | 32 bytes from the RNG = the seed (store it). Public key = last 32 bytes of the imported key's `get_public():export('der')` | Lua scalar × B | trivial |
| **X25519** | Shared secret: **pure Lua** (lua-openssl ≤ 0.10 refuses X25519 in `derive` [V upstream]). Keygen: native via the PKCS#8 import and public export | Keygen in Lua too | Lua required unless P11 surprises; ~40 ms on the VM, est. 10–90 ms under LuaJIT |
| **ChaCha20-Poly1305, pairing (no AAD)** | lua-openssl `chacha20-poly1305` with the GET_TAG/SET_TAG ctrl | Pure Lua | Native likely [I → P12] |
| **ChaCha20-Poly1305, session (AAD)** | **Pure Lua** (RFC 8439). Frames are small and rare; est. ≤ 1 ms under LuaJIT. Add `bit` when present | Optional speed-ups: lua-openssl `update(aad, true)` if P13 shows ≥ 0.9.2, or native raw ChaCha20 (`C4:Encrypt` per P7, or `cipher.encrypt('chacha20')`) plus Lua Poly1305 | Pure Lua is enough; native AAD is unlikely on 3.4.x [I] |
| **Secure random** | `openssl.random(n)` (RAND_bytes) | SHA-512 over three `C4:UUID('RANDOM')` strings (≥ 366 bits of OS entropy [V] `API 9_helper/_19.5-uuid.md`) plus `C4:GetTime()`. Never `math.random` | Native [I → P14]; fallback documented [V] |

**Consequences for the build:**

1. Ship the driver with `jit="1"`, as the Hue drivers do [V-hw]. Keep everything PUC-compatible, since Director falls back to PUC on a LuaJIT load failure [V `FUND 7_driverworks_and_luajit/_1-OS3LUAJIT.md`].
2. Run every pure-Lua job longer than about 50 ms as a resumable job in timer slices: SRP; Ed25519 and X25519 if they end up in Lua under PUC.
3. Write the pure-Lua core without `bit` wherever it is natural: the field arithmetic, Poly1305 and the bignum need none. Use `bit` only for ChaCha20 and SHA-512, with an arithmetic path when `bit` is missing. busted then exercises both: with a LuaBitOp-semantics `bit` stand-in in the fake runtime, and without it.
4. Self-test vectors live in the spec **and** run at driver start for whichever back ends were chosen.

## 9. Probe list (run once on the controller, read-only)

Run these once through this project's dev loop, or a one-off probe driver like the AWOL project's `tools/probes/`, with `jit="1"`. They are read-only:

- no network, files, persisted data, properties or bindings;
- keys exist only in memory;
- every call is wrapped in `pcall`, and every result is reported as text.

Vectors marked † are RFC test vectors; the rest were computed with Python `cryptography` 46.0.5 / `hashlib` on the VM [M].

Preamble (our own code):

```lua
local function hex(s) return (s:gsub('.', function(c) return string.format('%02x', c:byte()) end)) end
local function unhex(h) return (h:gsub('%x%x', function(x) return string.char(tonumber(x, 16)) end)) end
local function say(...) print('PROBE', ...) end -- or the dev loop's report line
local function try(tag, f, ...) local r = { pcall(f, ...) }; say(tag, tostring(r[1]), tostring(r[2]), tostring(r[3])); return r[1], r[2], r[3] end
local CLOCK = os.clock or function() return C4:GetTime() / 1000 end
```

| # | Lua (exact) | Expect | Decides |
|---|---|---|---|
| P1 | `say('P1', _VERSION, type(jit), jit and jit.version, jit and jit.arch, jit and select(1, jit.status()))`. Then `local k = {}; for n in pairs(bit or {}) do k[#k+1] = n end; table.sort(k); say('P1 bit', type(bit), table.concat(k, ','), type(bit32))`. Then `say('P1 sem', bit.bxor(0xffffffff, 1), bit.rol and bit.rol(0x80000001, 1), bit.tohex and bit.tohex(-1))`. Then `say('P1 os', C4:GetVersionInfo().version)` | `Lua 5.1`, LuaJIT 2.1, `jit.status()` true/false, `bit` keys (expect LuaBitOp's), `bxor` → `-2` (signed) | JIT on or not (×5–20 or ×2–4); whether `rol`/`ror` exist |
| P2 | `local d = C4:GetSupportedDigests(); local k = {}; for n, v in pairs(d) do k[#k+1] = n .. '=' .. tostring(v.Size) end; table.sort(k); say('P2', table.concat(k, ' '))` | a `SHA512` (or similar) key with `Size` 64 | the exact digest name |
| P3 | `try('P3a', C4.Hash, C4, 'SHA512', 'abc', { return_encoding = 'HEX' })`. Then `try('P3b', C4.Hash, C4, 'SHA512', '\0\1\255abc', { return_encoding = 'HEX', data_encoding = 'NONE' })` and `try('P3c', C4.Hash, C4, 'SHA512', '0001ff616263', { return_encoding = 'HEX', data_encoding = 'HEX' })`. Then `say('P3d', #(C4:Hash('SHA512', 'abc', { return_encoding = 'NONE' }) or ''))` | P3a† `ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f`. P3b = P3c = `b870dd4ed07a6b96604f195a1bd2f6d90bf8bc10fe1c175ee3e9c14f98319103649a4b4b242a142170d9f9dea49306c2f30fe5aed798e2c5cda0d32d9e046485`. P3d = 64 | SHA-512 native; whether `NONE` is binary-safe, or `HEX` is needed |
| P4 | `try('P4a', C4.HMAC, C4, 'SHA512', string.rep('\11', 20), 'Hi There', { return_encoding = 'HEX' })`. Then `try('P4b', C4.HMAC, C4, 'SHA512', string.rep('aa', 131), unhex('54657374205573696e67204c6172676572205468616e20426c6f636b2d53697a65204b6579202d2048617368204b6579204669727374'), { return_encoding = 'HEX', key_encoding = 'HEX' })`. Then `try('P4c', C4.HMAC, C4, 'SHA512', '00ff00ff', '000102', { return_encoding = 'HEX', key_encoding = 'HEX', data_encoding = 'HEX' })` | P4a† RFC 4231 TC1 `87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cdedaa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854`. P4b† TC6 `80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f3526b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598`. P4c `94ba75d9f5391abaaa605f188d636143cd791fa4eee57d8fc245a753032ff838aeea465a9e650a18840d112b92d9aa72ea21144eff61bfeed4cad9cb790dd8cf` | HMAC-SHA512 native; keys over block size and keys with NUL |
| P5 | `try('P5a', C4.HMAC, C4, 'SHA512', '', 'x', { return_encoding = 'HEX' })` and `try('P5b', C4.HMAC, C4, 'SHA512', string.rep('00', 64), '78', { return_encoding = 'HEX', key_encoding = 'HEX', data_encoding = 'HEX' })`. Then HKDF through our helper: IKM = `unhex('0102…20')` (bytes 1..32), salt `Pair-Verify-Encrypt-Salt`, info `Pair-Verify-Encrypt-Info`, L = 32 | P5a either equals P5b or errors (both are fine; this decides the empty-salt path). HKDF = `0e03934adc601caf1f61ffe0e59d8ece61d60baf6a034d62b64d3c0b06ce3ba2` | the empty salt; HKDF correct |
| P6 | `local c = C4:GetSupportedCiphers(); local k = {}; for n, v in pairs(c) do if n:lower():find('chacha') then k[#k+1] = n .. ' bs=' .. tostring(v.BlockSize) .. ' key=' .. tostring(v.KeyLength) .. ' iv=' .. tostring(v.IVLength) end end; say('P6', #k, table.concat(k, '; '))` | e.g. `ChaCha20 … iv=16`, `ChaCha20-Poly1305 … iv=12` [I] | whether native ChaCha20 is reachable through `C4:` |
| P7 | With the name from P6: `try('P7', C4.Encrypt, C4, NAME, '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f', '01000000000000000000004a00000000', '4c616469657320616e642047656e746c656d656e206f662074686520636c617373206f66202739393a204966204920636f756c64206f6666657220796f75206f6e6c79206f6e652074697020666f7220746865206675747572652c2073756e73637265656e20776f756c642062652069742e', { key_encoding = 'HEX', iv_encoding = 'HEX', data_encoding = 'HEX', return_encoding = 'HEX', padding = false })` | † RFC 8439 §2.4.2 `6e2e359a2568f98041ba0728dd0d6981e97e7aec1d4360c20a27afccfd9fae0bf91b65c5524733ab8f593dabcd62b3571639d624e65152ab8f530c359f0861d807ca0dbf500d6a6156a38e088a22b65e52bc514d16ccf806818ce91ab77937365af90bbf74a35be6b40b8eedf2785e42874d` | native keystream for the hybrid AEAD |
| P8 | `local ok, o = pcall(require, 'openssl'); say('P8', ok, ok and o.version()); say('P8n', ok and o.version(true))`. Then `for _, m in ipairs({'bn','cipher','digest','hmac','kdf','pkey','mac','random','srp','ec','rsa','dh','ssl'}) do say('P8m', m, ok and type(o[m])) end` | lua-openssl string, `Lua 5.1`, OpenSSL text; `srp`/`ec`/`rsa`/`dh`/`ssl` nil [V doc]; the others present [I] | the library and OpenSSL versions; which modules exist |
| P9 | `local bn = o.bn; local N = bn.number('X' .. NHEX)` (NHEX = RFC 5054 3072-bit prime). Then `say('P9a', bn.tohex(bn.powmod(5, 2, N)))`, `say('P9b', bn.isone(bn.powmod(5, bn.sub(N, 1), N)))`, `say('P9c', bn.tohex(bn.text('\1\0')))`. Time it: `local t = CLOCK(); for _ = 1, 3 do bn.powmod(5, bn.text(o.random(128)), N) end; say('P9t', CLOCK() - t)` | `19` (=25), `true` (Fermat), `0100` (= 256; output case and zero padding as returned), the time in ms | native modexp; byte conversions |
| P10 | `local k = o.pkey.read(unhex('302e020100300506032b657004220420' .. '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60'), true, 'der')`, then `local pub = k:get_public(); say('P10a', hex(pub:export('der')):sub(-64))`. Then `local ok, sig = pcall(function() return o.digest.signInit(nil, k):sign('') end); say('P10b', ok, ok and hex(sig) or tostring(sig))` and `say('P10c', o.digest.verifyInit(nil, pub):verify(sig, ''))`. Then `local bad = sig:sub(1, 63) .. string.char((sig:byte(64) + 1) % 256); say('P10d', tostring(o.digest.verifyInit(nil, pub):verify(bad, '')))`. Last: `try('P10e', o.pkey.sign, k, '')` | P10a† `d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a`. P10b† `e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b` (RFC 8032 §7.1 TEST 1). P10c `true`. P10d not `true`. P10e error [I] | native Ed25519 |
| P11 | `local a = o.pkey.read(unhex('302e020100300506032b656e04220420' .. '77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a'), true, 'der')` and `local b = o.pkey.read(unhex('302a300506032b656e032100' .. 'de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f'), false, 'der')`. Then `say('P11a', hex(a:get_public():export('der')):sub(-64))` and `try('P11b', function() return hex(o.pkey.derive(a, b)) end)` | P11a† `8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a`. P11b† `4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742` if lua-openssl ≥ 0.11, else the error "only support DH or EC private key" [I] (RFC 7748 §6.1) | native X25519 keygen; derive (expected no) |
| P12 | `local C = o.cipher; local K = unhex('000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f'); local nonce = unhex('0000000050532d4d73673035'); local e = C.encrypt_new('chacha20-poly1305', K, nonce); local ct = e:update('hello companion') .. e:final(); local tag = e:ctrl(C.EVP_CTRL_GCM_GET_TAG, 16); say('P12a', hex(ct .. tag))`. Then `local d = C.decrypt_new('chacha20-poly1305', K, nonce); d:ctrl(C.EVP_CTRL_GCM_SET_TAG, tag); say('P12b', d:update(ct), d:final())`, and the same with one tag byte flipped: P12c | P12a `5c9fee01068c4e49d95fbd421b269e785c8235a80f0307695fb8445e3d5cd6`. P12b `hello companion`. P12c `final` fails | native AEAD for pairing messages |
| P13 | `local e = C.encrypt_new('chacha20-poly1305', unhex('808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f'), unhex('070000004041424344454647')); local ok13, r13 = pcall(e.update, e, unhex('50515253c0c1c2c3c4c5c6c7'), true); say('P13a', ok13, type(r13) == 'string' and #r13 or tostring(r13))`. Then `local ct = e:update(PT) .. e:final(); say('P13b', hex(ct), hex(e:ctrl(C.EVP_CTRL_GCM_GET_TAG, 16)))` (PT = the P7 plaintext). Then `say('P13c', hex(C.encrypt('chacha20', PT, K, unhex('01000000000000000000004a00000000'))))` | P13a gives length 0 only on ≥ 0.9.2. Before that, the AAD is enciphered as plaintext (length 12) and P13b will not match. P13b† ct `d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b6116`, tag `1ae10b594f09e26a7e902ecbd0600691` (RFC 8439 §2.8.2). P13c = the P7 expectation | native AEAD with AAD (session); raw ChaCha20 through lua-openssl |
| P14 | `local r1, r2 = o.random(32), o.random(32); say('P14a', #r1, r1 ~= r2)`. Then `say('P14b', C4:UUID('RANDOM'), C4:UUID('RANDOM'))` | `32 true`; two different v4 UUIDs | the RNG choice |
| P15 | The calibration loop below, run as the driver will run (JIT as P1 reports). If `jit` exists, also once more after `jit.off(calib, true)` (switches off only this function) | VM PUC: `102607` in 190–205 ms [M]; same checksum on the controller | the real slowdown factor for §6 |

```lua
-- P15 calibration (our own code): same checksum everywhere, time scales with Lua speed
local function calib(n)
	local floor = math.floor
	local a, b, t = {}, {}, {}
	for i = 0, 15 do a[i] = 40000 + i; b[i] = 50000 + 3 * i end
	for _ = 1, n do
		for i = 0, 30 do t[i] = 0 end
		for i = 0, 15 do
			local ai = a[i]
			for j = 0, 15 do t[i + j] = t[i + j] + ai * b[j] end
		end
		for i = 0, 14 do t[i] = t[i] + 38 * t[i + 16] end
		for i = 0, 15 do local v = t[i]; a[i] = v - floor(v / 65521) * 65521 end
	end
	return a[0] + a[15]
end
local t0 = CLOCK(); local sum = calib(20000); say('P15', sum, (CLOCK() - t0) * 1000)
```

**After the probe.**

- P10 and P12 pass: pair-verify uses native Ed25519 and native AEAD; only X25519 (about 2 × 40 ms on the VM) stays in Lua.
- P9 passes: SRP is native.
- P13 fails, as expected on 3.4.x: the session AEAD is pure Lua.
- The probe should be run again on an OS 4.x controller before the driver claims OS 4 support. The `C4:Encrypt` cipher list changed in 4.0.0 [V], and the lua-openssl build may be newer there.
