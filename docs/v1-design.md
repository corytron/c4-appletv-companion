# v1 contract: follow the Apple TV's power and drive the room (#2)

Status: contract, 2026-12-04, branch `feature/2-v1-power` (PR #11). It builds on [design.md](design.md) (goals and the owner's decisions, §4), [edge-cases-appletv.md](edge-cases-appletv.md) and [edge-cases-control4.md](edge-cases-control4.md) (per-case rules: these are part of this contract), [research/companion-protocol.md](research/companion-protocol.md) (the wire spec), [research/crypto-feasibility.md](research/crypto-feasibility.md), [research/hardware-2026-12-04.md](research/hardware-2026-12-04.md) and [research/controller-probes-2026-12-04.md](research/controller-probes-2026-12-04.md) (what was measured). Where those notes disagree with this file, this file wins. Volume through the Apple TV (B) gets its own issue (#13) and contract after the research note `research/volume-routing.md`.

## 1. What v1 does

1. **Pairs** with one Apple TV over the Companion protocol: a Composer action starts pair-setup, the TV shows a PIN, the dealer types it into a property, and the driver stores its long-term keys in persisted data (`C4:PersistSetValue`), never in a property.
2. **Finds the box by identity** (`rpMRtID`) with one-shot mDNS queries. The address and port are a cache, and an `Address` property is a fallback only for networks without multicast (design §3.3).
3. **Holds one encrypted Companion session** per box: pair-verify, `_systemInfo` with a static `_i`, `_sessionStart`, `_interest` for `SystemStatus` and `TVSystemStatus`, `FetchAttentionState`. Power comes from the pushes (state 1 asleep; 2 screensaver, 3 awake and 4 idle count as on). A liveness `FetchAttentionState` goes out every 15 s, asleep too (owner, Q16; #76 since 1.2).
4. **Drives one room** (one driver per box and per room, Q3), by the rules of design §3 item 4 and §4. Wake turns the room on only if it is off, at once, and already at the wake's early sign (#19, below). Sleep turns it off after 2 s (owner, 2026-12-04, #19; 5 s before), only if the Apple TV is still its source. Room Off puts the box to sleep. A room selecting the Apple TV wakes it. The first reading after a connect never acts. Commands never repeat. A person's Room Off wins.
5. **Shows its state** in Composer (status properties), and gives programming events, variables and conditionals for everything it does automatically, whether or not automation is on (edge-cases-control4 §4).

## 2. Platform facts every module relies on (measured on the house controller, OS 3.4.3)

- **Lua and libraries:** Lua 5.1 under LuaJIT 2.1 with the JIT on. `bit` (LuaBitOp: `band bor bxor bnot lshift rshift arshift rol ror tobit tohex bswap`); no `bit32`. lua-openssl **0.8.5**: `bn`, `cipher`, `digest`, `hmac`, `pkey`, `random` are present; `kdf`, `mac`, `ec`, `srp`, `dh`, `rsa`, `ssl` are absent.
- **Native crypto**, where only the calls listed here are allowed:
  - `C4:Hash("SHA512", data, {data_encoding="NONE"|"HEX", return_encoding="NONE"|"HEX"})`.
  - `C4:HMAC("SHA512", key, data, {key_encoding, data_encoding, return_encoding})`. An empty key is refused, so pass 64 zero bytes.
  - `C4:Encrypt("ChaCha20", key, iv16, data, {key_encoding, iv_encoding, data_encoding, return_encoding, padding=false})`, where `iv16` = the 4-byte little-endian block counter followed by the 12-byte nonce.
  - `openssl.bn` (`number`, `text`, `powmod`, `mul`, `add`, `sub`, `mod`, `tohex`, `totext`).
  - `openssl.pkey.read(der, isPrivate, "der")`, `:get_public()`, `:export("der")`.
  - `openssl.digest.signInit(nil, key):sign(msg)` and `verifyInit(nil, pub):verify(sig, msg)`. A raise counts as failure.
  - `openssl.cipher.encrypt_new/decrypt_new("chacha20-poly1305", key, nonce12)` with `ctrl(16, 16)` (get the tag) and `ctrl(17, tag)` (set it). Use these **only without AAD**: `final()` returning nil means the tag failed.
  - `openssl.random(n)`.
- **Our own Lua:** the X25519 shared secret (`pkey.derive` is missing in 0.8.5) and Poly1305 for the session frames, which carry AAD.
- **Room:**
  - `C4:SendToDevice(room, "SELECT_VIDEO_DEVICE", {deviceid=proxy})` selects within about 40 ms.
  - `C4:SendToDevice(room, "ROOM_OFF", {})` turns the room off within about 30 ms.
  - `C4:SendToDevice(room, "GET_WATCH_DEVICES", {})` returns `<sources><source><id>…</id><type>…</type></source>…</sources>`.
  - The room variables: 1000 CURRENT_SELECTED_DEVICE (0 = off), 1010 POWER_STATE, 1026 ROOMOFF_IS_LINKED and 1027 SELECTIONS_LINKED, watched with `C4:RegisterVariableListener` (unregister first). The callback fires once at once.
- **Apple TV (tvOS 27.2.1):**
  - `FetchAttentionState` is answered, even while asleep.
  - Sleep is pushed about 0.2 s after a Companion Sleep. Wake is pushed about 5 s after the button press or the Companion Wake.
  - At a remote wake the box pushes `SupportedActions` (and `TopShelfItems`) about 4 s **before** the Awake push (the driver log of 2026-12-04: 16:07:10.676 → 16:07:14.589, 15:59:37.337 → 15:59:41.346); after a Companion Wake, `SupportedActions` about 1.2 s after the command and the Awake about 5 s after it. At a sleep, `SupportedActions` come about 1 s before the Asleep push and again within about 15 ms after it.
  - The connection survives sleep, and connecting to an asleep box does not wake it.
  - The stock driver's Menu tap on ON wakes the box, and Room Off leaves it awake.

## 3. Modules, interfaces and owners

All modules sit under `src/appletv_companion/atv/` (`require "atv.<name>"`) as plain Lua 5.1 tables of functions. Byte strings are Lua strings, and hex strings are only for logs and tests. No module touches a global except through the injected `C4` it is given, or `rawget(_G, "C4")` in `crypto.lua` and `transport.lua`. Errors are returned as `nil, "reason"`; modules raise only on programming errors. Each module has a busted spec at `tests/spec/<module>_spec.lua`.

### 3.1 Crypto: agent **K**

- `atv/crypto.lua`:
  - `sha512(data) → 64 bytes`
  - `hmac_sha512(key, data) → 64 bytes`
  - `hkdf_sha512(ikm, salt, info, len) → bytes` (an empty salt is 64 zero bytes)
  - `random(n) → bytes`
  - `ed25519_public(seed32) → pub32`
  - `ed25519_sign(seed32, msg) → sig64`
  - `ed25519_verify(pub32, msg, sig64) → bool` (never raises)
  - `ed25519_keypair() → seed32, pub32`
  - `x25519_keypair() → priv32, pub32`
  - `x25519(priv32, peer_pub32) → shared32 | nil, err` (from `x25519.lua`)
  - `aead_seal(key32, nonce12, plaintext, aad_or_nil) → ciphertext .. tag16`
  - `aead_open(key32, nonce12, ct_and_tag, aad_or_nil) → plaintext | nil`

  With no AAD, the AEAD uses native lua-openssl. With AAD, it uses native ChaCha20 through `C4:Encrypt` plus Poly1305 from `poly1305.lua`, in constant-time tag comparison. Both paths must give identical results when the AAD is empty.
- `atv/x25519.lua`: RFC 7748 scalar multiplication in pure Lua 5.1 (optionally using `bit`), checked against RFC 7748 §5.2 and §6.1.
- `atv/poly1305.lua`: RFC 8439 §2.5 in pure Lua 5.1, checked against RFC 8439 §2.5.2 and §2.8.2 (through `crypto.aead_seal`).
- `atv/srp.lua`: the SRP-6a client exactly as `research/companion-protocol.md` §5.2 computes it (3072-bit group, SHA-512, user `Pair-Setup`), on `openssl.bn`:
  - `srp.new(pin_string) → client`
  - `client:step(salt, server_pub_B) → A_bytes, M1_bytes | nil, err`
  - `client:verify(M2) → bool`
  - `client.K → session key bytes`

  It is sliced so that no single call runs longer than one modexp (the driver calls it from a timer).
- `tests/helpers/c4_crypto.lua`: implements `C4:Hash`, `C4:HMAC`, `C4:Encrypt` (ChaCha20 only), `C4:GetSupportedDigests` and `C4:GetSupportedCiphers` over the local lua-openssl 0.8.5, with the controller's measured behaviour (an empty HMAC key is refused, and the encodings). Agent **T** wires it into the fake C4 runtime.

### 3.2 Codecs: agent **W**

- `atv/opack.lua`:
  - `encode(value) → bytes`
  - `decode(bytes) → value, next_pos | nil, err`

  It covers research §3, including pointers. Data (bytes) and strings are distinguished by a wrapper: `opack.data(bytes)` marks a byte string to encode as data, and decode returns data as `{ __data = bytes }`, with `opack.is_data(v)`. Integers, floats, booleans, nil (`opack.null`), arrays (`{n=…}` or sequences, with `opack.array(t)`) and dicts. Key order is deterministic (sorted) unless `opack.ordered({ {k,v}, … })` is given, so tests can match pyatv's bytes.
- `atv/tlv8.lua`:
  - `encode(list_of_{type, value}) → bytes`, which fragments values over 255 bytes
  - `decode(bytes) → map type → value | nil, err`, which joins the fragments
- `atv/frame.lua`:
  - `frame.encode(type, payload) → bytes` (1-byte type and 3-byte big-endian length)
  - `frame.reader() → r`, where `r:push(bytes)` returns a list of `{type, payload}`
  - `frame.session(read_key, write_key, aead) → s`, with `s:seal(type, payload) → frame bytes` and `s:open(type, header4, body) → payload | nil`

  The session uses the 12-byte little-endian counter nonces of research §2.3, the header as AAD, and one counter per direction. `aead` is the interface of §3.1, injected so the spec can run on its own.
- Test vectors: produce them from pyatv itself (`.venv/bin/python -I` with `local/ref/pyatv` read-only), store them as fixtures under `tests/fixtures/` with invented keys only, and say in a header comment how they were made.

### 3.3 Protocol: agent **P**

- `atv/pairing.lua`, a pure state machine with no I/O. It is given a `send(frame_type, opack_table)` function and receives `on_frame(frame_type, opack_table)`:
  - `setup(pin_supplier) → machine`, the pair-setup M1–M6 of research §5. `pin_supplier(cb)` is called when M2 arrives, and the driver calls `cb(pin)` later.
  - `verify(credentials) → machine`, the pair-verify M1–M4 of research §6.
  - Each machine reports `on_done(result)` or `on_error(reason)`. `result` is the credentials `{ltsk=, ltpk=, atv_id=, atv_ltpk=, client_id=}` for setup, or the session keys `{read_key=, write_key=}` for verify.
- `atv/companion.lua`, the session over an injected transport `{ send(bytes), close() }`, receiving `on_bytes(bytes)`, `on_closed(reason)`:
  - `companion.new(transport, credentials, opts) → c` (`opts`: `clock`, `timers`, `log`)
  - `c:start()`: verify, then the connect sequence of research §7.3
  - `c:request(name, content, cb)`, which matches `_x` (transaction ids)
  - `c:hid(code)` (one release-only `_hidC`, research §7.9; volume 8 and 9 too)
  - `c:sleep()`, `c:wake()`
  - `c:on_power(fn(state_name, raw))`, with state_name `asleep`, `awake`, `screensaver`, `idle` or `unknown`
  - `c:close()`

  A liveness `FetchAttentionState` goes out every 15 s in every state (asleep too since #76), and two missed answers close the session with reason `stalled`. An answer that shows a state no push reported is taken as the box's push (#76: the gap is at most one probe).
- `tests/helpers/fake_atv.lua`: a Lua fake Apple TV that answers pair-verify and the session from fixtures (pyatv's own fake device, `local/ref/pyatv/tests/fake_device/`, or vectors generated with pyatv), and pushes power events on demand. It is good enough for the companion spec and for agent **A**'s app spec later.

### 3.4 Network: agent **N**

- `atv/mdns.lua`:
  - `query(service) → bytes`: a PTR query for `_companion-link._tcp.local`, with the QU bit as research §1.2 says
  - `parse(bytes) → list of {name, host, address, port, txt={...}} | nil, err`, a full RFC 1035 parse with name compression
  - `find(list, identity) → entry | nil`, which skips port-0 (sleep-proxy) answers
- `atv/transport.lua`, over the DriverWorks network APIs the research names (cite the SDK file for each call):
  - `transport.tcp(address, port, handlers) → t`: `C4:CreateTCPClient`, with `t:send(bytes)`, `t:close()`, and `handlers.on_connect`, `on_bytes`, `on_closed`
  - `transport.mdns_query(handlers, timeout_ms)`: the dynamic UDP binding of research §1.4 to 224.0.0.251:5353 from an ephemeral port, which calls `handlers.on_answer(entries)` and then `on_done()`
- `tests/helpers/fake_net.lua`: fakes for `C4:CreateTCPClient` and the network-binding calls. It installs onto the fake C4 runtime (`fake_net.install(C4)`), and lets a spec play the far end.

### 3.5 Room: agent **R**

- `atv/room.lua`: the rules of §1 item 4 as a pure state machine. Its inputs are:
  - `on_power(state, origin)`, where origin is `push`, `first` (first reading after a connect), `reconnect`, `early` (an early sign of a wake, #19) or `lost`
  - `on_room_variable(var, value)`
  - `on_settings(t)`

  Its outputs go through an injected `actions`: `select_room()`, `room_off()`, `sleep_box()`, `wake_box()`, `fire_event(name)`, `set_variable(name, value)`, `last_action(text)`, plus injected `timers` and `clock`. It implements the guards of edge-cases-control4 §2–§3 and edge-cases-appletv §3 (G1–G9, R1–R6, S1–S6, C1–C5, L1–L11) as they apply with the owner's decisions. Every case a spec covers names its row.
- `atv/store.lua`: credentials and the last identity, address and port in `C4:PersistSetValue` / `PersistGetValue` under one key, versioned. It also provides a redactor for the dev loop (`devloop.set_redactor`) that removes `ltsk` and session keys from any log line.

#### Early wake (#19, owner 2026-12-04)

The room came on too late after a Siri Remote wake: about 6 s after the button (the Awake push ~5 s, then the 1 s `WAKE_HOLD`). Now:

- `atv/app.lua` routes `SupportedActions` and `TopShelfItems` to the room as `on_power("awake", "early")` only while the connection's last reading shows the box asleep; `atv/companion.lua` does not change its power state for them.
- `atv/room.lua` takes an early sign as a wake only after the box has been asleep at least `EARLY_WAKE_MIN_ASLEEP_MS` (2 s; a sleep's own burst follows its Asleep within ~15 ms), once per sleep, under every guard of a pushed wake (Room Automation, R1–R7, never on a first reading, never a wake of Control4's, the quiet windows), and selects at once.
- `Apple TV Woke`, `POWER_STATE` and `AWAKE` still change only at the real push: they report what the box reports, and programming keyed on them keeps one event per wake. `Turned Room On` fires when the room follows, so it can come before `Apple TV Woke`.
- One automatic room-on per wake: an Awake within 20 s (`C4_WAKE_WINDOW_MS`) of an early sign that acted selects nothing again.
- No Awake within `EARLY_WAKE_CONFIRM_MS` (10 s): if the box is still known asleep, the room is still on the Apple TV and nobody changed the room since, the room is turned off again (Last Action: "the Apple TV did not wake within 10 s of its early sign"). A person's change of the room, a lost connection or Room Automation Off ends the check and leaves the room as it is. After such a sign, no other early sign acts until the box falls asleep again.
- An early sign while a room off after a sleep is pending (a Room Off Delay over 2 s) keeps the room on as a wake would (S3), and the check turns it off if no Awake comes.
- `WAKE_HOLD_MS` is 0 for an ordinary pushed wake: it let a quick sleep cancel a select (S5, F1), but the box pushes one clean edge per wake and per sleep (hardware T6), and a sleep right after a wake still turns the room off after Room Off Delay.

### 3.6 Test infrastructure: agent **T**

- lua-openssl 0.8.5 for the local and CI tests. Locally, `tools/setup-checks.sh` extracts `libssl-dev` with `apt-get download` + `dpkg -x` into `~/.local/ssl-dev`, fixes the `.so` symlinks, and runs `luarocks --local --lua-version=5.1 install openssl 0.8.5-1` with `OPENSSL_DIR`, `OPENSSL_INCDIR`, `OPENSSL_LIBDIR`, `CFLAGS="-O2 -fPIC -I<inc>/x86_64-linux-gnu -Wno-error=incompatible-pointer-types -Wno-error=int-conversion -Wno-error=implicit-function-declaration -std=gnu99"` and `LIBFLAG="-shared -L<lib>"`. This was proven on this VM on 2026-12-04. In CI, `apt-get install libssl-dev` and the same rock. Pin the rock's source hash if luarocks allows it.
- `tools/check.sh` and `tools/parallel.py busted`: put `luarocks --local path` into the busted environment, and fail clearly (with how to fix it) when `require "openssl"` fails.
- `tests/helpers/fake_c4.lua`: load `tests/helpers/c4_crypto.lua` when present (K writes it), and add timers (`C4:SetTimer` or the API the AWOL fake uses), `C4:PersistSetValue/GetValue`, `C4:RegisterVariableListener`/`UnregisterVariableListener` with the immediate first callback, and `C4:SendToDevice` recording, each citing its SDK file.
- The CI and Release workflows, `tools/setup-checks.sh`, `tools/check.sh`, `tools/parallel.py`, `tests/helpers/fake_c4.lua`, `tests/spec/fake_harness_spec.lua`.

### 3.7 Research for B: agent **V** (read-only)

`docs/research/volume-routing.md` answers:
- How Control4 routes a room's volume: the Video Volume and Audio Volume connections, the `AUDIO_VOLUME` connection class, and which proxy (or which bindings on a driver without one) can sit there.
- How a driver can forward volume to the receiver's proxy, and keep the UI's level and mute right, when the Apple TV is not the source.
- The proxy and connection the companion would need, and whether it can be added to this driver without changing its `<capabilities>` later.

The stock driver's 7001 "Room Selection - Output" (`AUDIO_SELECTION`, `AUDIO_VOLUME`) is a lead. Sources: `~/c4-tools/reference/` (proxy protocols, the room docs) and Control4's dealer docs on the web.

### 3.8 Coordinator

- `atv/app.lua`, the glue: discovery → connect → verify → session → room, with the reconnect policy of edge-cases-appletv N4/N6/N10, and the PIN flow.
- `driver.lua`, `driver.xml` (properties, actions, events, variables and conditionals of §4), `www/documentation.html` and `CHANGELOG.md`.
- The dev build, the hardware tests and the PR.

## 4. The driver surface (driver.xml)

Based on edge-cases-control4 §4, simplified for one room per driver:

- **Properties (dealer):**
  - `Apple TV`: `DEVICE_SELECTOR`, the stock driver's media_player proxy, the source this driver selects.
  - `Room`: `DEVICE_SELECTOR` of rooms, single.
  - `Room Automation`: Off / On, default **Off**.
  - `Switch From Another Source`: No / Yes, default No.
  - `Room Off Delay (s)`: 0–300, default **2** (owner, 2026-12-04, #19; 5 before).
  - `Sleep At Room Off`: Off / On, default On.
  - `Wake On Room Select`: Off / On, default On; the stock driver's Menu taps must be off.
  - `Address`: fallback only.
  - `Pairing PIN`.
  - `Debug Mode`.
- **Properties (read-only):**
  - `Driver Version`
  - `Status` (one line: paired? connected? why not?)
  - `Apple TV Found` (name, model and tvOS of the paired box)
  - `Power` (Asleep, Awake, Screensaver, Idle, Unknown)
  - `Last Action` (one dated line: what was done or not done, and why)
- **Actions:**
  - `Pair With Apple TV`: lists the boxes found, pairs with the one named in `Apple TV Name` or with the only one, and then waits for `Pairing PIN`.
  - `Forget Pairing`
  - `Reconnect Now`
- **Events:** `Apple TV Woke`, `Apple TV Slept`, `Turned Room On`, `Turned Room Off`, `Put Apple TV To Sleep`, `Woke Apple TV`, `Connection Lost`, `Pairing Needed`.
- **Variables:** `POWER_STATE` (STRING), `AWAKE` (BOOL), `CONNECTED` (BOOL).
- **Conditionals:** `Apple TV is awake`, `Apple TV is connected`.
- **No proxy in this driver, ever:** an update cannot add a proxy (Fundamentals 14/_2, [research/volume-routing.md](research/volume-routing.md)). B (#13) is either the zero-code binding of the stock driver's 7001 AUDIO_VOLUME output in the room's Video Volume slot (test VR1) or a separate `avswitch` driver that sends volume through this one.

## 5. Control4 guidelines

`docs/c4-av-guidelines.md` is the checklist. v1 follows it in these ways:
- Automation is off by default and works per room.
- Every automatic action has a programming twin (an event or variable).
- Nothing relies on CEC.
- A person's command always wins over automation.
- The driver never changes another driver's settings itself. The stock driver's Menu taps are switched off by the dealer, and the documentation says so.

Departures, with reasons: the room commands `SELECT_VIDEO_DEVICE` and `ROOM_OFF` are Snap One sample and library practice, not the published API, verified on OS 3.4.3.

## 6. Ownership and rules for agents

| Agent | Files it may create or edit |
|---|---|
| K | `src/appletv_companion/atv/{crypto,x25519,poly1305,srp}.lua`, `tests/spec/{crypto,x25519,poly1305,srp}_spec.lua`, `tests/helpers/c4_crypto.lua`, `tests/fixtures/crypto_*` |
| W | `atv/{opack,tlv8,frame}.lua`, their specs, `tests/fixtures/{opack,tlv8,frame}_*`, `tools/proto/vectors_codec.py` |
| P | `atv/{pairing,companion}.lua`, their specs, `tests/helpers/fake_atv.lua`, `tests/fixtures/{pairing,companion}_*`, `tools/proto/vectors_protocol.py` |
| N | `atv/{mdns,transport}.lua`, their specs, `tests/helpers/fake_net.lua`, `tests/fixtures/mdns_*` |
| R | `atv/{room,store}.lua`, their specs |
| T | `.github/workflows/ci.yml`, `.github/workflows/release.yml`, `tools/setup-checks.sh`, `tools/check.sh`, `tools/parallel.py` and their tests in `tools/tests/`, `tests/helpers/fake_c4.lua`, `tests/spec/fake_harness_spec.lua` |
| V | `docs/research/volume-routing.md` |

All agents:
- No agent runs `git`. Others are writing the rest of the checkout at the same time.
- Read the SDK docs in `~/c4-tools/reference/` and cite them; never copy them or Snap One code.
- pyatv (MIT, `local/ref/pyatv`) is read and cited, never copied. Write our own Lua.
- Lua 5.1, tabs, `.luacheckrc`, busted style as the existing specs.
- `luacheck src tests` and `busted tests` must pass for your files (`eval "$(luarocks --local --lua-version=5.1 path)"` first for openssl), and `python3 tools/lua_limits.py` too.
- Only invented keys and the placeholders of scaffold-design §2 go in fixtures. Never use the house's identity, address or the credentials in `local/`.
- Read `docs/c4-av-guidelines.md` and `docs/c4-lighting-guidelines.md` if one exists. The Control4 rules in `CLAUDE.md` apply.
