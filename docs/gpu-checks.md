# GPU checks

Four optional checks that the maintainer runs on his own machine, where a
shared NVIDIA card and his GPU toolkit (`~/projects/gpu-toolkit`, private,
VM-side only, never a dependency of the driver) take on work that is too
large or too slow for the ordinary checks: a Monte Carlo of the room
logic, a large ChaCha20-Poly1305 oracle, fuzzing of the decoders, and a
check that the committed icons are what their tool draws.

Nothing here is needed to build, test or contribute to the driver. CI runs
none of these checks. What CI does run from this work is the committed
oracle (`tests/spec/oracle_spec.lua` over
`tests/fixtures/oracle/chacha20poly1305.jsonl`), on the CPU, inside the
ordinary `lua-test` check.

## Running them

`tools/check.sh` runs them with every other check, as `gpu-roomsim`,
`gpu-oracle`, `gpu-fuzz` and `gpu-icons`; `tools/check.sh --only gpu-fuzz`
runs one. Each script under `tools/gpu/` also runs on its own.

They look for the toolkit at `GPU_TOOLKIT` (default
`~/projects/gpu-toolkit`) and need its Python, `$GPU_TOOLKIT/.venv/bin/python`.
Without it, as on a contributor's machine or in CI, each one prints
`skip <name> (no GPU toolkit)` and passes, with `--strict` too:

```
GPU_TOOLKIT=/nonexistent tools/check.sh --strict
```

The toolkit falls back to the CPU on its own when the shared card is
busy, so a check never waits for the card. Scratch files go to
`build/gpu/` (gitignored); nothing is written to `/tmp`.

## The checks

| Check | Script | What it does | Fails when | Time |
|---|---|---|---|---|
| `gpu-roomsim` | `tools/gpu/roomsim.sh` | the toolkit's `roomsim`, a vectorized model of `room.lua`'s timers and states, over a million randomized trials (seed 1) | any invariant violation happens in a trial that lost no power push (`--fail-on-violation`) | about 15 s |
| `gpu-oracle` | `tools/gpu/oracle.sh` | the toolkit's `cryptovec` makes the ChaCha20 keystreams on the GPU, Python `cryptography` checks each one and gives every tag; `tests/spec/oracle_spec.lua` then runs over the vectors in one shard a core | the driver's Lua gives other bytes than the oracle for any vector | 20 000 vectors (the check) about 10 s; 100 000 (the script alone) about 30 s |
| `gpu-fuzz` | `tools/gpu/fuzz.sh` | the toolkit's `fuzzgen` makes structure-aware OPACK and TLV8 inputs and mutates them on the GPU; `tools/gpu/fuzz_runner.lua` decodes them with `atv/opack.lua` and `atv/tlv8.lua` on every core | a decoder raises, or returns nil without a reason, instead of returning nil and a reason | 100 000 inputs a format about 20 s, most of it starting the generator |
| `gpu-icons` | `tools/gpu/icons.sh` | draws the icons again with `tools/icons/make_remote_icon.py` into `build/gpu/icons/` and compares them with the committed PNGs with the toolkit's `imgdiff` (SSIM and mean difference) | a committed icon differs beyond `imgdiff`'s thresholds | a few seconds on the GPU |

Times are on the maintainer's RTX 4080 and 32 cores; they grow when other
jobs share the machine.

`gpu-roomsim` skips with a line that says so while the toolkit's `roomsim`
has no `--fail-on-violation`. The `roomsim` model is the toolkit's, not
this repository's: when it reports a violation, the trial it prints is a
scenario to check against `room.lua` and `docs/design.md`, which may show a
gap in the driver or in the model.

`gpu-fuzz` takes a new random seed each run and prints it;
`FUZZ_SEED=<seed> tools/gpu/fuzz.sh` runs the same inputs again.
`FUZZ_COUNT` and `ORACLE_COUNT` change the sizes.

## The oracle

The driver seals and opens Companion frames with ChaCha20-Poly1305 and the
frame header as AAD. The controller's lua-openssl cannot take AAD, so the
driver builds the AEAD itself (RFC 8439, section 2.8): the ChaCha20
keystream from `C4:Encrypt`, the tag from its own `atv/poly1305.lua`
([`v1-design.md`](v1-design.md), sections 2 and 3.1). The oracle checks
that construction against an implementation it shares no code with:

- `aead`: `atv/crypto.lua`'s seal and open with the vector's AAD, a flipped
  tag bit refused, and with an empty AAD also the lua-openssl path, which
  must give the same bytes. Every length from 0 to 129 bytes, the 64-byte
  block boundaries up to 1024, AAD of 0 to 64 bytes.
- `frame`: `atv/frame.lua`'s session at frame counters 0, 1, 2, 2^32-1,
  2^32, 2^32+1 and 2^53-1 (the nonce, the header as AAD, seal and open).
- `poly1305`: `atv/poly1305.lua` alone, on the edge inputs of RFC 8439
  appendix A.3, all-ones keys and messages, and every length 0 to 80.
- `chacha20`: the specs' fake `C4:Encrypt` (lua-openssl) with the IV the
  driver builds (a 4-byte little-endian block counter, then the nonce), so
  that the fake is known to take the layout the controller was measured to
  take and the `aead` vectors test the driver's code, not a quirk of the
  fake. The driver always starts at block 0; vectors that cross the 32-bit
  block counter are kept in the file and not run.

The committed file holds 437 vectors (about 250 KB): `tools/gpu/oracle.sh
--fixture` writes it again (the same bytes each time) and runs the spec
over it. `ORACLE_FILE=<file> busted tests/spec/oracle_spec.lua` runs the
spec over any file of the same format. Every input is invented (SHA-256
chains of fixed labels and a seeded generator); nothing names a device.
