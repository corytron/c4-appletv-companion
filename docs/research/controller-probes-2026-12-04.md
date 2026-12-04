# Controller probes, 2026-12-04 (dev build 11, the dev loop)

Run on the house controller through the dev loop's signed development commands (`src/appletv_companion/atv/devcmds.lua`: `Crypto Probe`, `Room Probe`, `Room Lists`). All of them are read-only. The raw log stays in `build/dev/` on the VM. Below, device ids are the placeholders of `docs/scaffold-design.md` §2 (room 9100, the stock driver's proxy 9002).

## Platform (P1)

- **OS 3.4.3**, `_VERSION` Lua 5.1, **LuaJIT 2.1** (x86) with the **JIT on**.
- `bit` is present with `arshift, band, bnot, bor, bswap, bxor, lshift, rol, ror, rshift, tobit, tohex` (LuaBitOp semantics: `bxor(0xffffffff, 1)` = -2). `bit32` is absent.
- Calibration (P15): checksum 102607 in **170 ms** with the JIT and 1781 ms without it. The VM's plain Lua takes 190–205 ms. **So pure Lua on this controller, JIT on, runs about as fast as plain Lua on the VM**, and the VM benchmarks of `crypto-feasibility.md` §6 hold as they are.

## Crypto (P2–P14), against the expectations of `crypto-feasibility.md` §9

| Probe | Result | Verdict |
|---|---|---|
| P2 | `SHA512`=64 among 22 digests | name `SHA512` |
| P3 | SHA-512 of "abc" matches the RFC vector. Binary input works with `data_encoding = "NONE"` and with `HEX` (same digest). Binary output is 64 bytes. | **native SHA-512** |
| P4 | RFC 4231 TC1 and TC6 match; a key with NUL bytes in HEX matches | **native HMAC-SHA512** |
| P5 | An empty key is refused ("The value of the key parameter is invalid"). 64 zero bytes work. HKDF-SHA512 over `C4:HMAC` matches the expected `0e03…3ba2`. | **HKDF in our Lua over C4:HMAC; an empty salt is passed as 64 zero bytes** (identical by RFC 2104) |
| P6, P7 | `C4:GetSupportedCiphers` lists `ChaCha20` (iv 16) and `ChaCha20-Poly1305` (iv 12). The ChaCha20 keystream matches RFC 8439 §2.4.2. | native ChaCha20 through `C4:Encrypt` |
| P8 | lua-openssl **0.8.5**. Modules `bn, cipher, digest, hmac, pkey, random` present; `kdf, mac, srp, ec, rsa, dh, ssl` absent. | as documented |
| P9 | `bn.powmod` correct (Fermat check on the 3072-bit prime). **About 220 ms per 3072-bit modexp.** | **native SRP-6a maths** |
| P10 | Ed25519 private key import, public key, and `digest.signInit(nil, k):sign` all match RFC 8032 TEST 1; verify is true. A tampered signature makes `verify` raise instead of returning false. `pkey.sign` refuses (invalid digest type). | **native Ed25519**; a raise during verify counts as failure |
| P11 | X25519 private key import, and its public key, match RFC 7748 §6.1. `pkey.derive` fails ("An unknown error occurred"). | X25519 **public key native; the shared secret in our Lua** |
| P12 | `chacha20-poly1305` through `cipher.encrypt_new`/`decrypt_new` with `ctrl(16/17)` tag get/set: the ciphertext and tag match. Decryption works. **A tampered tag makes `final()` return nil instead of raising.** | **native AEAD for the pairing messages (no AAD)**; nil from `final()` counts as failure |
| P13 | Data passed as AAD is enciphered as plaintext (length 12), so the RFC 8439 §2.8.2 vector does not match. Raw `chacha20` through lua-openssl matches. | **no native AEAD with AAD** (lua-openssl < 0.9.2): the session frames use native ChaCha20 with **Poly1305 in our Lua** |
| P14 | `openssl.random(32)` works; `C4:UUID("RANDOM")` gives v4 UUIDs | `openssl.random` for keys and salts |

**Result:** the Companion client is feasible on OS 3.4.3 with little of our own crypto. Two primitives are ours: the X25519 shared secret (tens of ms, once per connect) and Poly1305 (cheap, `bit` is present). Everything else is native: SHA-512, HMAC, HKDF over HMAC, Ed25519, SRP's modexp, ChaCha20, the pairing AEAD, and the random source. Run these probes again on an OS 4.x controller before claiming OS 4 support (`crypto-feasibility.md` §9).

## Room (K1, K4 of `edge-cases-control4.md` §7), read-only

- **K1.** `C4:GetDeviceVariables(room)` answers with every room variable (id, name, type, value, hidden, readonly). The house room confirms the ids:
  - 1000 CURRENT_SELECTED_DEVICE (0 while off)
  - 1001 CURRENT_AUDIO_DEVICE, 1002 CURRENT_VIDEO_DEVICE
  - 1003 AUDIO_VOLUME_DEVICE, 1004 VIDEO_VOLUME_DEVICE
  - 1008 CURRENT_VIDEO_PATH
  - 1010 POWER_STATE, 1011 CURRENT_VOLUME
  - 1015 CURRENT_VOLUME_DEVICE_ID
  - 1023 VOLUME_IS_LINKED, 1024 LINKED_ROOM_LIST, 1026 ROOMOFF_IS_LINKED, 1027 SELECTIONS_LINKED
  - 1030 MEDIA_SCENE_ACTIVE, 1038 CURRENT_VIDEO_AUDIO_DEVICE

  `C4:RegisterVariableListener(room, v)` succeeds for each, and `OnWatchedVariableChanged` fires once at once with the current value, as documented.
- **K4.** `C4:SendToDevice(room, "GET_WATCH_DEVICES", {})` **returns** an XML string, `<sources><source><id>PROXY</id><type>HDMI</type></source>…</sources>`. That is the room's Watch list with proxy ids, and the stock driver's proxy (9002) is in it. `GET_LISTEN_DEVICES` returns the Listen list the same way. **So a driver can find every room in which the Apple TV is a video source**, which `edge-cases-control4.md` R4 had marked as not possible with documented calls. Treat it as Snap One library practice, not documented API, verified on 3.4.3. `C4:GetProjectItems()` answers too, about 1.1 MB, so it is too big to parse routinely.

## Room commands from Lua (K2, K3) and the stock Menu tap (K6a), with the owner, room free

Run at about 15:01 from the dev device, with the room off. The pyatv logger on the VM held a Companion connection to the Apple TV, which was found **awake**, so it was put to sleep first (Companion Sleep; Asleep push 0.2 s later).

- **K2:** `C4:SendToDevice(room, "SELECT_VIDEO_DEVICE", { deviceid = 9002 })` **selects the Apple TV**. The call returns `<device>9002</device>`. Within about 40 ms the room's watched variables follow: 1008 (the video path: the stock driver's HDMI output, the receiver, the display), then 1000 and 1002 = 9002, then 1010 POWER_STATE = 1. The owner saw the room come on normally.
- **K6a:** the stock driver's `Send Menu Tap on ON` **wakes a sleeping box**: the Awake push arrived about 6 s after the select.
- **K3:** `C4:SendToDevice(room, "ROOM_OFF", {})` **turns the room off**: 1010 = 0, then 1008 empty, then 1002 and 1000 = 0, all within about 30 ms. The owner saw everything turn off. At Room Off the stock driver's Menu activity reached the box (a burst of `SupportedActions` events), and **the box stayed awake**: nothing sleeps it today.
- The room ended off and the box awake, as found.

## Still to run
- K1 timing: the listeners stay registered on the dev device and log every change of the watched variables while the room is used normally.
- K5–K11 as `edge-cases-control4.md` §7 lists them.

## The v1 driver on the house (dev build 25 and its reloads, 15:54–16:09)

The owner was at the TV; Room Automation was off for steps 1–2 and on for 3–6. The stock driver's `Send Menu Tap on ON` and `Send Menu Tap/Hold on OFF` were set to False before step 3 (owner, Q13).

1. **Discovery from the controller:** the dynamic UDP binding's multicast query reached both Apple TVs on the LAN, so the `Apple TV Box` list filled with two boxes. The `Room` and `Apple TV Source` lists filled from `GetDevicesByC4iName` and `GET_WATCH_DEVICES`.
2. **Pairing in our Lua:** `Pair With Apple TV` connected, the TV showed a PIN, and the PIN entered in `Pairing PIN` completed SRP-6a and M5/M6. Pair-verify followed, with the connect sequence and the state read by `FetchAttentionState`, all within a second. After each dev-loop reload the stored pairing reconnected by itself in about 3 s.
3. **Power:** a remote sleep and wake arrived as `TVSystemStatus` 1 and 3 within milliseconds of each push. A screensaver push (2) was seen and counted as on.
4. **Sleep → room off:** a remote sleep turned the room off 5 s later (Room Off Delay).
5. **Wake → room on:** a remote wake turned the room on to the Apple TV about 1 s after the Awake push (the WAKE_HOLD).
   - The first try was held back: a wake 5 s after the driver's **own** Room Off fell inside the 20 s quiet window meant for someone else's Room Off.
   - Fixed in `atv/room.lua`: the driver's own Room Off starts no quiet window. With the fix, the wake turned the room on.
6. **Control4 Room Off → box sleeps:** the Apple TV was put to sleep 10 s after the Room Off (Sleep At Room Off; SLEEP_GUARD), and stayed asleep. The owner saw everything turn off.

**Measured on the controller (Crypto Timing, the JIT on):** X25519 key pair 1.1 ms (native), X25519 shared secret 15 ms (our Lua), Ed25519 signature 2 ms, crypto self-test 45 ms.
