# Companion protocol: wire-level specification for the Lua client

Research note, 2026-12-04. Read-only research; nothing here was sent to the LAN. Scope: the minimum feature set of `docs/design.md` §3 — find the box, pair once, pair-verify on every connect, follow its power state, send Wake and Sleep.

## How to read this

- **[V]** = read in source. pyatv citations are `file:function` under `local/ref/pyatv/` (pyatv 0.18.0 per `pyatv/const.py`, the snapshot of 2026-06-19). Control4 citations are files under `~/c4-tools/reference/` (abbreviated `api/…` for `docs-driverworks-api/source/includes/…`, `fund/…` for `docs-driverworks-fundamentals/source/includes/…`).
- **[I]** = inferred, taken from a forum post, or only true of pyatv's *fake* device (`tests/fake_device/companion.py`, which models what pyatv expects, not what Apple does).
- **[D]** = derived here. These are byte strings and test vectors I computed on the VM with pyatv's own `support/opack.py` and `auth/hap_tlv8.py` and Python `cryptography`, using invented keys and ids. They are fixtures for busted specs, not captures.
- Placeholders: the Apple TV is 10.0.2.180 and the controller is 10.0.2.10. Every id and key below is invented.
- Hex is written without spaces unless spaces help reading. "LE" means little-endian, "BE" big-endian.

pyatv is MIT-licensed. This note describes its behaviour and cites it. It does not copy it.

---

## 1. Discovery (mDNS)

### 1.1 What the box announces

| Item | Value | Mark |
|---|---|---|
| Service type | `_companion-link._tcp.local` | [V] `protocols/companion/__init__.py:scan` |
| Port | Taken from the SRV record on every scan. pyatv never hard-codes it. | [V] `companion/__init__.py:companion_service_handler` (uses `mdns_service.port`) |
| Port changes | The handoff says the port changes, so rediscover it when a connect fails. | [I] |
| Address | The A record of the SRV target. pyatv picks the first address that is not link-local (169.254/16). | [V] `core/mdns.py:ServiceParser.parse` |
| TXT keys | Compared case-insensitively | [V] `core/mdns.py:_decode_properties` (CaseInsensitiveDict) |

The TXT keys that matter:

| Key (as announced) | Used by pyatv for | Use for us | Mark |
|---|---|---|---|
| `rpMRtID` | The device's unique id ("static on tvOS 16, maybe earlier") | Confirms it is the same box after an address change. Store it at pairing time. | [V] `helpers.py:get_unique_id` |
| `rpFl` | Pairing flags (hex string such as `0x36782`). `flags & 0x04` means pairing is disabled, `flags & 0x4000` means PIN pairing is supported. | Tells the owner to set Allow Access to "Everyone on the Same Network". pyatv's comment records `rpFl` 0x62792 for "All on the same network" and 0x627B6 for "Only devices in same home" (pairing disabled). | [V] `companion/__init__.py:service_info` and the comment above `PAIRING_DISABLED_MASK` |
| `rpMd` | Model (for example `AppleTV6,2`) | Show it in Composer | [V] `companion/__init__.py:device_info` |
| `rpVr` | "Likely protocol version" (for example `195.2`) | Log it | [V] docs only: `docs/documentation/protocols.md` §Service Discovery |
| `rpHA`, `rpHN`, `rpAD`, `rpHI`, `rpBA` | Not used. They rotate. | Ignore | [V] same doc table; [V] not referenced in `pyatv/` code |
| `rpMac` | Not used (appears only in `scripts/atvproxy.py`'s key map) | Ignore | [V] |

### 1.2 What pyatv sends

pyatv has two query paths of its own and two more built on `zeroconf`. `pyatv/__init__.py:scan` picks: with `hosts` and no aiozc it uses `UnicastMdnsScanner`, and without hosts it uses `MulticastMdnsScanner` [V].

**Unicast to the host.** `core/mdns.py:unicast` and `UnicastDnsSdClientProtocol`:
- One UDP socket created with `remote_addr=(host, 5353)` and no local port, so the **source port is ephemeral, not 5353**. That makes it an RFC 6762 §6.7 *legacy unicast* query [V]. The destination is the **box's own unicast IP**, port 5353 [V].
- The query (`core/mdns.py:create_service_queries`, `support/dns.py:DnsMessage.pack`) [V]:
  - ID `0x35FF`.
  - Flags `0x0120` (RD and AD set: the `DnsMessage` default).
  - PTR questions (type 12) with qclass `0x8001`, which is the **QU bit** plus class IN, for up to four of the scanned service types. A `_sleep-proxy._udp.local` PTR question is always appended.
  - No answer, authority or additional records.
- The query is resent **every 1 s** until `timeout` (default 4 s) expires or as many responses arrive as queries were sent [V] `UnicastDnsSdClientProtocol._resend_loop` / `datagram_received`.
- Before querying, `core/scan.py:UnicastMdnsScanner._get_services` **"knocks"**: it opens TCP connections to ports 3689, 7000, 49152 and 32498 to wake a box held by a Bonjour Sleep Proxy [V] `support/knock.py`. **The driver must not do this**: waking the box is exactly the event that turns the room on [I].

**Multicast.** `MulticastMdnsScanner`, `mdns.multicast`:
- Sends the same queries to 224.0.0.251:5353 from a socket bound to 5353 and from one socket per local address [V] `core/mdns.py:multicast`, `support/net.py:mcast_socket`.
- If every service in a reply has port 0, it flags `deep_sleep` (the reply came from a sleep proxy). It then sends type-ANY unicast queries to the address that answered [V] `MulticastMdnsScanner.datagram_received`.

[D] The exact bytes pyatv's unicast path would send for Companion alone (73 bytes; the second question is the appended sleep-proxy one):
```
35ff 0120 0002 0000 0000 0000
0f5f636f6d70616e696f6e2d6c696e6b 045f746370 056c6f63616c 00  000c 8001
0c5f736c6565702d70726f7879 045f756470 056c6f63616c 00  000c 8001
```
[D] A minimal legacy query (44 bytes). The ID is any non-zero value, the flags are 0, there is one question, and the QU bit is clear:
```
4331 0000 0001 0000 0000 0000  0f5f636f6d70616e696f6e2d6c696e6b045f746370056c6f63616c00 000c 0001
```

### 1.3 The RFC 6762 rules that decide the format

All of these were read in RFC 6762 at rfc-editor.org [V]:
- **§6.7.** A query whose source port is not 5353 is a legacy query. The responder **MUST** reply by unicast to the query's source IP and port. The reply **MUST** repeat the query ID and the question. The TTL SHOULD be at most 10 s. The cache-flush bit MUST NOT be set. So the ID is ours to match replies with, and any non-zero value works.
- **§5.5.** A query sent by unicast to port 5353 is answered as if its questions were QU. The responder SHOULD drop it if the source is not on its local subnet. The controller is on the same subnet as the box [I: confirm on site].
- **§5.4.** The QU bit asks for a unicast answer. For a legacy query (§6.7) the reply is unicast anyway, so pyatv's QU bit is harmless but not needed.
- **§18.6 and §18.9.** RD and AD MUST be ignored on reception, so pyatv's `0x0120` flags are tolerated.
- **§18.3 and §18.11.** A non-zero OPCODE or RCODE makes the message **silently ignored**, so send 0 for both.

### 1.4 Can a Control4 driver send and receive this? (documented APIs only)

| API | What it gives | OS | Verdict | Mark |
|---|---|---|---|---|
| `C4:GetDiscoveryInfo(idBinding)` | SDDP, DDDP and UPnP data only (uuid, ip, model…) | 2.10+ | **No mDNS** | [V] `api/32_serial_network_device/_8-GetDiscoveryInfo.md` |
| `C4:CreateNetworkConnection(id, addr)` + `C4:NetPortOptions(id, 5353, "UDP", {MIRROR_UDP_PORT=false,…})` + `C4:NetConnect(id, 5353, "UDP")`, then `C4:SendToNetwork(id, 5353, query)`, with replies in `ReceivedFromNetwork(id, port, data)` | A dynamic UDP "connection" (binding 6000–6999, no XML needed). `MIRROR_UDP_PORT` defaults to false, so the source port is **not** 5353, which makes the query a legacy query. `SendToNetwork` and `ReceivedFromNetwork` carry NUL bytes. | 1.6 (NetPortOptions 2.8) | **Recommended for OS 3.x and 4.x** | [V] `api/32_…/_1-CreateNetworkConnection.md`, `_25-NetPortOptions.md` (MIRROR_UDP_PORT), `_23-NetConnect.md` (IP type "TCP, UDP or MULTICAST"), `_20-SendToNetwork.md`, `_15-ReceivedFromNetwork.md`, `fund/11_connections/_7-USERDATAGRAMPROTOCOL.md`. That the source port is ephemeral when MIRROR is false is [I]: the doc only says it equals the destination when MIRROR is true. |
| Same as above with addr `224.0.0.251` | A legacy query to the multicast group. Every responder on the link answers by unicast to our ephemeral port (§6.7). This finds the box **without knowing its IP**, and the A record gives the address. | 1.6 | Option. Untested on the controller. | [I] Snap One's own `~/c4-tools/drivers-common-public/module/ssdp.lua` (`ssdpObject:connect`, `ssdpObject:sendDiscoveryPacket`, `ssdpObject:parseResponse`) uses this same pattern for SSDP: a dynamic binding to the multicast address 239.255.255.250, `NetConnect(…,1900,'UDP')`, `SendToNetwork`, and unicast "HTTP/1.1 200 OK" replies parsed from `ReceivedFromNetwork`. That shows Director delivers unicast replies to a multicast-addressed UDP binding [V that the library does it; I that it works for 5353]. Read only, never vendor it. |
| `C4:CreateServer(0, "", true)` (UDP server) + `C4:ServerSend(port, payload, address)` | Could originate a datagram to an address, but the **`address` parameter exists only from OS 4.0.0** | 4.0 | Not usable on the house's 3.4.3 | [V] `api/33_server_sockets/_2-CreateServer.md`, `_6-ServerSend.md` ("Enhanced in 4.0.0 with address param") |
| `C4:SendBroadcast(payload, port[, sourcePort])` | Broadcasts only, not multicast or unicast; `sourcePort` from 4.0.0 | 2.10 | Not suitable | [V] `api/32_…/_18-SendBroadcast.md` |
| Passive listening on 224.0.0.251:5353 (to hear the box's own announcements when it wakes) | Would need a socket bound to 5353 and joined to the group. No documented API joins a group. `MIRROR_UDP_PORT=true` would bind 5353, which may conflict with the controller's own mDNS responder. | — | Not documented; do not rely on it | [I] |

On OS 3.x, `ReceivedFromNetwork` has no `from` argument (it was added in 4.0.0) [V]. Take the address from the A record in the reply.

**Recommended discovery procedure** [I, design proposal]:
1. Start with the address property (the owner sets a DHCP reservation) or the last address found.
2. Send one legacy unicast query to that address on 5353 using the network-connection method. Send it 3 times, 1 s apart, like pyatv, with ID = a fixed non-zero value and one PTR question for `_companion-link._tcp.local`. No knock.
3. Match replies on the ID. Read the SRV port, the A address and `rpMRtID` from the TXT record.
4. If nothing answers, try the multicast-address variant once. If that also fails, keep the last known port and report "not found".
5. Rediscover only when a TCP connect fails or a session drops, never on a timer (the polling rule).

### 1.5 Parsing a reply (DNS message, RFC 1035)

- Header: 12 bytes BE (`id, flags, qd, an, ns, ar`) [V] `support/dns.py:DnsHeader`.
- Skip the questions (name, type 2 bytes, class 2 bytes).
- Read the records from **answers and additional records together**. pyatv merges them [V] `ServiceParser.add_message`. Each record is name, type, class, TTL (4 bytes), rdlength (2 bytes), rdata [V] `DnsResource.unpack_read`.
- Names use **compression pointers**: a length byte with its top two bits set (`0xC0`) followed by a 14-bit offset. Follow them [V] `support/dns.py:parse_domain_name`.
- Record types: PTR (12) gives the instance name. SRV (33) is priority, weight, port (each 2 bytes BE) then the target name. TXT (16) is a sequence of length-prefixed `key=value` strings; a string with no `=` is a key with an empty value [V] `parse_txt_dict`. A (1) is 4 bytes. Ignore AAAA, NSEC and anything else.
- Clear the top bit of the class field (cache-flush) before comparing class to IN [I; standard mDNS].
- A service whose SRV port is 0, or that has a PTR but no SRV, came from a sleep proxy (`deep_sleep`) [V] `MulticastMdnsScanner.datagram_received`.

---

## 2. Transport and frame format

### 2.1 Connection

- Plain TCP to `<addr>:<companion port>`. The protocol carries its own encryption [V] `protocols/companion/connection.py:CompanionConnection.connect`.
- Control4 options:
  - `C4:CreateTCPClient()` with `:OnConnect/:OnRead/:OnDisconnect/:OnError/:Connect(host, port)`. Arm reads with `:ReadAtLeast(1)` and re-arm inside `OnRead`. `:Write(data)` appears in the documented example; it has no page of its own in this doc snapshot [V] `api/14_lua_tcp_client/_1-Overview.md`, `_3-Connect.md`, `_9-OnRead.md`, `_12-ReadAtLeast.md`, `_7-OnDisconnect.md`.
  - `:Option("keepalive", true)` turns on TCP keep-alive [V] `_11-Option.md`.
  - Not in `OnDriverInit` [V] (stated on every page).
  - `CreateNetworkConnection` with TCP works too [V], but its `KEEP_CONNECTION` reconnects on Director's schedule, not ours.
- **One TCP connection per pairing attempt, and a new one for normal use.** pyatv pairs on its own connection and closes it, then connects again and pair-verifies [V] `companion/pairing.py:CompanionPairingHandler.close`, `protocol.py:CompanionProtocol.start`.

### 2.2 Frame

```
+--------+----------------------+------------------------+
| type   | length (3 bytes, BE) | payload (length bytes) |
| 1 byte |                      |                        |
+--------+----------------------+------------------------+
```
[V] `connection.py:CompanionConnection.send` / `data_received` (HEADER_LENGTH = 4).

- `length` counts the payload as sent on the wire, **including the 16-byte Poly1305 tag** when encrypted [V] `send`: `payload_length += AUTH_TAG_LENGTH`.
- Receive loop: buffer the bytes. While the buffer holds at least 4 bytes, read `n` from bytes 1–3; if the buffer holds at least 4+n, cut out one frame and repeat [V] `data_received`.

Frame types [V] `connection.py:FrameType`:

| Value | Name | Used by us |
|---|---|---|
| 0x01 | NoOp | Receive: ignore. pyatv never sends it. |
| 0x03 | PS_Start | Pair-setup M1 (client → box) |
| 0x04 | PS_Next | Pair-setup M2–M6 (both directions) |
| 0x05 | PV_Start | Pair-verify M1 |
| 0x06 | PV_Next | Pair-verify M2–M4 |
| 0x07 | U_OPACK | Receive: treat as OPACK (pyatv does) |
| 0x08 | **E_OPACK** | Every session message after verify (both directions) |
| 0x09 | P_OPACK | Receive: treat as OPACK |
| 0x0A/0x0B | PA_Req/PA_Rsp | Not used |
| 0x10/0x11/0x12 | SessionStart…/SessionData | Not used |
| 0x20/0x21/0x22 | FamilyIdentity… | Not used |

Every payload of types 3–9 is one **OPACK dictionary** [V] `protocol.py:CompanionProtocol.frame_received`. Anything that is not a dict is ignored.

### 2.3 Encryption

- **Plain:** all pair-setup frames and pair-verify M1–M4.
- **Encrypted:** everything after pair-verify M4 has been *received*, in both directions [V] `protocol.py:_setup_encryption` (calls `enable_encryption` after `verify_credentials` returns).
- **Cipher:** ChaCha20-Poly1305 (IETF, 12-byte nonce, 16-byte tag appended to the ciphertext) [V] `support/chacha20.py:Chacha20Cipher` (uses ChaCha20Poly1305).
- **Keys** (derivation in §6.3):
  - outgoing (client → box): `HKDF-SHA512(salt="", info="ClientEncrypt-main")`
  - incoming: `HKDF-SHA512(salt="", info="ServerEncrypt-main")`

  [V] `protocol.py` constants `SRP_SALT`, `SRP_OUTPUT_INFO`, `SRP_INPUT_INFO`.
- **Nonce: a separate counter per direction, each starting at 0**, written **as a 12-byte little-endian integer**. For counter `c` that is `c` in bytes 0–7 (LE) and bytes 8–11 = 0 [V] `connection.py:enable_encryption` (`nonce_length=12`) + `chacha20.py:Chacha20Cipher.out_nonce/in_nonce`. **This differs from HAP and AirPlay**, which put 4 zero bytes first. Counter 1 is `01 00 00 00 00 00 00 00 00 00 00 00`.
- **AAD = the 4-byte frame header exactly as sent**, with the length that already includes the tag [V] `send` (`aad=header`), `data_received` (`aad=header`).
- **Empty payloads** (length 0) are neither encrypted nor decrypted, and the counter does not advance [V] `send`/`data_received` (`len(data) > 0` checks).
- **Every non-empty frame is decrypted, whatever its type**, before dispatch, so the counter advances even for frame types we ignore [V] `data_received` (decrypt happens before `FrameType(header[0])`). The counter is advanced before the tag check, so a frame with a bad tag still consumes a counter value [V] `chacha20.py:decrypt`.
- What the driver should do on a bad tag: close and reconnect [I].

[D] Worked example, with an invented key. The outgoing key is `c9cb8500…b8b9` from the vector in §6.4. FetchAttentionState (OPACK of §7.6) with xid 0x1234, counters 0 and 1:
```
nonce c=0: 000000000000000000000000
wire:      08000036 a2708b10ea0698507b0f5f7ea510e923e450b1325931b0c375a2184282e2b454cd70c21bc79346b867eb01900ca7d2a95ddf3757f611
nonce c=1: 010000000000000000000000
wire:      08000036 f9a9b42e78b20532f781f99676b5f6b5e6d13c28528bb03aaa4a9e86589520570f7b9f898c51823aa4006fc371d61eca1ac0ba2fd79c
```
(Header `08 000036`: 0x36 = 38 bytes of OPACK + 16 bytes of tag.) An incoming `SystemStatus` event `{state:1}` with incoming counter 0 under key `5c018d30…3b42`:
```
08000038 06731e764166641144fe02c634c23fcd68e5c38c918299ccb35292c7ce4c11f65556302879f44cef88e675cd0ae0a3514ff576a2001a84c5
```

---

## 3. OPACK

### 3.1 Type tags

The decoder must handle every tag in this table. The encoder needs only the rows marked "send". Sources: [V] `support/opack.py:_pack` / `_unpack`, `tests/support/test_opack.py`, `docs/documentation/protocols.md` §OPACK.

| Tag byte | Meaning | Encoding | We send it? |
|---|---|---|---|
| 0x01 / 0x02 | true / false | 1 byte | no |
| 0x03 | terminator of an "endless" list/dict | — | decode only |
| 0x04 | null | 1 byte | no |
| 0x05 | UUID | +16 bytes (UUID byte order) | decode only |
| 0x06 | absolute time | +8 bytes; pyatv reads it as an LE integer | decode only |
| 0x07 | −1 | docs only; **pyatv's decoder raises on it** | decode as −1 [I] |
| 0x08–0x2F | integer 0–39 | `0x08 + n` | **send** |
| 0x30 / 0x31 / 0x32 / 0x33 | integer, 1/2/4/8-byte LE | tag + bytes | **send** (pyatv chooses the smallest width that fits: ≤0xFF → 0x30, ≤0xFFFF → 0x31, ≤0xFFFFFFFF → 0x32, else 0x33) |
| 0x35 | float32 LE | +4 | decode |
| 0x36 | float64 LE | +8 | **send** (only `1000.0` in `_touchStart`, so it can be the constant `36 0000000000408f40`) |
| 0x40–0x60 | UTF-8 string, length 0–32 | `0x40 + len` + bytes | **send** |
| 0x61 / 0x62 / 0x63 / 0x64 | string, length in 1/2/3/4 bytes LE | tag + len + bytes | send 0x61 for 33–255 bytes |
| 0x6F | NUL-terminated string | docs only; pyatv cannot decode it | decode [I] |
| 0x70–0x90 | data (bytes), length 0–32 | `0x70 + len` + bytes | **send** |
| 0x91 / 0x92 / 0x93 / 0x94 | data, length in **1/2/4/8** bytes LE (pyatv code and tests) | tag + len + bytes | **send** 0x91 (≤255) and 0x92 (≤65535) |
| 0xA0–0xC0 | pointer to object index 0–32 | 1 byte | **send** (see §3.2) |
| 0xC1 / 0xC2 / 0xC3 / 0xC4 | pointer with a 1/2/3/4-byte LE index (pyatv decode; its encoder writes 8 bytes after 0xC4) | | decode |
| 0xD0–0xDE | list with 0–14 items | `0xD0 + n` + items | **send** (`_regEvents`) |
| 0xDF | endless list, ends with 0x03 | | decode (pyatv also *encodes* lists of 15 or more this way) |
| 0xE0–0xEE | dict with 0–14 pairs | `0xE0 + n` + key,value… | **send** |
| 0xEF | endless dict, ends with 0x03 | | decode |

Points where the sources conflict, and how they apply to us:
- The docs table gives data tags 0x93 and 0x94 as 3- and 4-byte lengths. pyatv's code and tests use 4 and 8 [V `test_pack_longer_raw_bytes`]. None of our messages reaches 64 KiB, so only 0x91 and 0x92 occur. The 412-byte pairing payload in the docs' M2 capture uses `0x92 9c01` [V], which settles 0x92.
- pyatv's decoder treats integers as **unsigned** [V]. Every integer we exchange is positive.

### 3.2 Pointers (the object table)

**Decoding** [V] `opack.py:_unpack`:
- Keep a list. After decoding any value, append it unless it is one of:
  - true, false or null;
  - a small integer (0x08–0x2F);
  - a list or a dict;
  - a value already in the list (pyatv compares by value).
- A pointer byte `0xA0+i` (or `0xC1–0xC4` + index) stands for `list[i]`.
- The list belongs to one top-level message: start a new one for every frame.
- Keys and values share the same list.

**Encoding.** For the messages below, pyatv's output (which the box accepts) uses pointers:
- `_systemInfo`: the key `_i` inside `_c` repeats the top-level key, so it is written `a0`.
- `_hidC`: the key `_hidC` inside `_c` repeats the value of `_i`, so it is written `a1`.
- `_touchStart`: the second `1000.0` is written `a5`.

Rule that reproduces pyatv byte for byte on every message we send [D, all round-trips checked]:
- Keep a list of the encodings already emitted, in order. Leave out every encoding that is 1 byte long, and leave out lists and dicts.
- When a value's full encoding equals an entry in the list, emit a pointer (`0xA0+index`) instead.

Warning [D]: pyatv's *encoder* does put lists and dicts in its table, after their contents. Its *decoder* does not. A value repeated after a nested dict therefore gets a wrong pointer. For example, `{"_c":{"x":1},"_i":"foo","_t":"foo"}` packs to `…425f74 a4`, which decodes back as `"_t"`. None of our messages triggers this. The Lua encoder must follow the decoder's rule above, not copy pyatv's table.

Whether Apple's decoder also accepts a literal repeat instead of a pointer is [I] (very likely). Using pointers keeps the bytes identical to what pyatv has verified against real boxes.

### 3.3 Lua 5.1 caveats

- Lua 5.1 numbers are doubles, which hold integers exactly only up to 2^53.
  - The `_sid` sent in `_sessionStop` is 64-bit: `remote_sid << 32 | local_sid` [V] `api.py:_session_start`. Write its 8 LE bytes from the two 32-bit halves; never compute the number.
  - Decode 0x33 integers as two 32-bit halves, or as an 8-byte string used only for comparison.
- Keep the xid below 2^31 (§7.2).
- There is no `string.pack` in Lua 5.1: write the LE byte packers yourself. The only float we send is a constant.
- Keys are compared as byte strings. pyatv decodes strings as UTF-8, but every key we need is ASCII.

### 3.4 Every message we send, as bytes [D]

Each line is the OPACK payload, then the full plaintext frame (before encryption), with xid 0x1234 counting up. Dict key order is pyatv's insertion order: `_i, _t, _c, _x` [V] `api.py:_send_command` builds `{_i,_t,_c}` and then `protocol.py:exchange_opack`/`send_opack` appends `_x`.

```
FetchAttentionState      08000026 e4 425f69 534665746368417474656e74696f6e5374617465 425f74 0a 425f63 e0 425f78 313412
_interest SystemStatus   08000035 e4425f69495f696e746572657374425f7409425f63e14a5f7265674576656e7473d14c53797374656d537461747573425f78313512
_interest TVSystemStatus 08000037 e4425f69495f696e746572657374425f7409425f63e14a5f7265674576656e7473d14e545653797374656d537461747573425f78313612
_interest _iMC           0800002d e4425f69495f696e746572657374425f7409425f63e14a5f7265674576656e7473d1445f694d43425f78313712
_hidC Wake (release)     08000021 e4425f69455f68696443425f740a425f63e2455f684274530a a1 15 425f78313812
_hidC Sleep (release)    08000021 e4425f69455f68696443425f740a425f63e2455f684274530a a1 14 425f78313912
_hidC Wake (press)       08000021 e4425f69455f68696443425f740a425f63e2455f6842745309 a1 15 425f78313a12
_sessionStart            0800004b e4425f694d5f73657373696f6e5374617274425f740a425f63e2455f737276545a636f6d2e6170706c652e747672656d6f74657365727669636573445f736964 3240e20100 425f78313b12
TVRCSessionStart         0800003a e4425f69505456524353657373696f6e5374617274425f740a425f63e15250726f746f636f6c56657273696f6e4b657943312e32425f78313c12
_touchStart              0800003d e4425f694b5f746f7563685374617274425f740a425f63e3475f686569676874 360000000000408f40 445f74466c08465f7769647468 a5 425f78313d12
_tiStart                 0800001b e4425f69485f74695374617274425f740a425f63e0425f78313e12
_systemInfo              080000b4 e4425f694b5f73797374656d496e666f425f740a425f63ea 435f626608 435f6366310002 455f636c466c3080 a0 4c303132333435363738396162 465f696473494491243030303030303030 2d303030302d343030302d383030302d303030303030303030303031 465f70756249445146463a37303a37393a36313a37343a3736 435f7366310001 435f7376463137302e3138 456d6f64656c4a6950686f6e6531302c36 446e616d65457079617476 425f78313f12
_sessionStop             0800004e e4425f694c5f73657373696f6e53746f70425f740a425f63e2455f737276545a636f6d2e6170706c652e747672656d6f74657365727669636573445f736964 3340e20100b3150000 425f78314012
```

Reading the FetchAttentionState line byte by byte:

| Bytes | Meaning |
|---|---|
| `08 000026` | E_OPACK, 38 bytes |
| `e4` | dict with 4 entries |
| `42 5f69` | "_i" |
| `53 46657463…` | "FetchAttentionState" (19 characters → 0x40+0x13) |
| `42 5f74` / `0a` | "_t" = 2 |
| `42 5f63` / `e0` | "_c" = {} |
| `42 5f78` / `31 3412` | "_x" = 0x1234 (2-byte integer) |

The `_systemInfo` line uses `_i`="0123456789ab", `_idsID` = the 36-byte client id (sent as **data**, tag 0x91 0x24, §7.4), `_pubID`="FF:70:79:61:74:76", model "iPhone10,6" and name "pyatv". The `_sessionStart`/`_sessionStop` lines use local sid 0x0001E240 and remote sid 5555.

Messages the box sends, as decode fixtures [D] (shapes from `docs/documentation/protocols.md` and the fake device):
```
response {}                 e3 425f63 e0 425f74 0b 425f78 313412
response {state:3}          e3425f63e14573746174650b425f740b425f78313412
error "No request handler"  e6425f69534665746368417474656e74696f6e5374617465425f78313412425f740b435f656331c6e5435f65644d52504572726f72446f6d61696e435f656d524e6f20726571756573742068616e646c6572
event SystemStatus state 1  e4425f694c53797374656d537461747573425f78320ed2962f425f63e145737461746509425f7409
_sessionStart response      e3425f63e1445f73696432ee3b0e56425f740b425f78313b12
```

---

## 4. TLV8 (inside `_pd`)

[V] `auth/hap_tlv8.py`.
- An item is `type (1 byte)`, `length (1 byte)`, `value`.
- A value longer than 255 bytes is written as consecutive items of the same type, 255 bytes each, then the remainder [V] `write_tlv`, `tests/auth/test_hap_tlv8.py` (256 bytes → `02ff`+255 bytes, then `0201`+1 byte).
- The reader concatenates the values of repeated types [V] `read_tlv`.
- pyatv's writer emits nothing for an empty value. Its reader concatenates any repeat of a type, consecutive or not. Our messages never repeat a type except as fragments.
- Integers inside TLV values (SeqNo, Error, BackOff) are little-endian [V] `stringify`.

| Type | Name | Type | Name |
|---|---|---|---|
| 0x00 | Method | 0x08 | BackOff (seconds, LE) |
| 0x01 | Identifier | 0x09 | Certificate |
| 0x02 | Salt | 0x0A | Signature |
| 0x03 | PublicKey | 0x0B | Permissions |
| 0x04 | Proof | 0x0C | FragmentData |
| 0x05 | EncryptedData | 0x0D | FragmentLast |
| 0x06 | SeqNo (State) | 0x11 | Name (Companion: OPACK `{"name":…}`) |
| 0x07 | Error | 0x13 | Flags |

The box's M2 also carries type **0x1B = 01**, which is unexplained [V] docs M2 capture; [V] modelled in `protocols/companion/server_auth.py:_m1_setup`. Ignore unknown types.

Error codes [V] `hap_tlv8.py:ErrorCode`:

| Code | Name |
|---|---|
| 1 | Unknown |
| 2 | Authentication |
| 3 | BackOff |
| 4 | MaxPeers |
| 5 | MaxTries |
| 6 | Unavailable |
| 7 | Busy |

[D] Pair-setup M3 layout: SeqNo `060103`, then PublicKey `03ff`+255 bytes, `0381`+129 bytes, then Proof `0440`+64 bytes. 457 bytes in all, so the OPACK form is `92 c901`.

---

## 5. Pair-setup (M1–M6), as pyatv's Companion path does it

Code path [V]:
- `companion/pairing.py:CompanionPairingHandler.begin/finish`
- `companion/auth.py:CompanionPairSetupProcedure`
- `auth/hap_srp.py:SRPAuthHandler.initialize/step1–step4`

The PIN appears on the TV after M1. The owner reads it, and the driver continues with M3. There is no client timeout between M2 and M3. Each later exchange waits 5 s for its answer [V] `protocol.py:DEFAULT_TIMEOUT`.

### 5.1 Every pairing frame's OPACK dict

| Msg | Frame | OPACK dict (key order as sent) | `_pd` TLV contents |
|---|---|---|---|
| M1 → | PS_Start 0x03 | `_pd`, `_pwTy`=1, `_x` | Method=00, SeqNo=01 |
| M2 ← | PS_Next 0x04 | `_pd` only in the docs' capture (pyatv's server model adds `_pwTy`=1) | SeqNo=02, Salt (16), PublicKey B (384, two fragments), 0x1B=01 |
| M3 → | PS_Next | `_pd`, `_pwTy`=1, `_x` | SeqNo=03, PublicKey A, Proof M1 (64) |
| M4 ← | PS_Next | `_pd` | SeqNo=04, Proof M2 (64) — or Error |
| M5 → | PS_Next | `_pd`, `_pwTy`=1, `_x` | SeqNo=05, EncryptedData |
| M6 ← | PS_Next | `_pd` | SeqNo=06, EncryptedData — or Error |

Sources: [V] `auth.py:start_pairing/finish_pairing`; `_pwTy`=1 means PIN [V docs].

**`_x` on auth frames.** pyatv 0.18.0 *does* add an `_x` key to auth frames: `exchange_auth` → `_exchange_generic_opack` → `send_opack`, which adds `_x` when it is missing [V] `protocol.py:send_opack`. The docs' older capture of M1 (`03000013e2435f706476000100060101455f7077547909`, 2 keys) has no `_x`; my re-encoding of that dict matches it byte for byte [D]. Both forms have worked against real boxes. Follow 0.18.0. One xid counter serves auth and session messages alike.

**Matching auth responses.** Auth responses carry no `_x`. Match them by frame type: a PS_Start or PS_Next request waits for the next **PS_Next**, and a PV_Start or PV_Next request waits for the next **PV_Next** [V] `protocol.py:exchange_auth`, `_handle_auth`.

[D] M1 exactly as 0.18.0 sends it, with xid 0x0100:
```
03000019 e3 435f7064 76 000100060101 455f7077547909 425f78 310001
```

### 5.2 SRP-6a exactly as computed (pyatv uses srptools)

Parameters [V] `hap_srp.py:step1`:

| Item | Value |
|---|---|
| Group | `PRIME_3072`, the RFC 5054 3072-bit group |
| g | 5 |
| Hash `H` | SHA-512 |
| Username `I` | `"Pair-Setup"` |
| Password `P` | the PIN as a 4-digit ASCII string (`str(pin).zfill(4)`, [V] `pairing.py:pin`) |
| Private `a` | pyatv passes the hex of its fresh 32-byte Ed25519 seed. Any fresh secret random value of 256 bits or more will do [I]. |

The formulas come from srptools 1.0.1, read at sources.debian.org (`srptools/context.py`, `common.py`, `utils.py`) [V].

srptools converts integers to bytes **big-endian, minimal length** (`int_to_bytes`). `PAD(x)` means left-padded to 384 bytes.

```
k  = H( N ‖ PAD(g) )                       (N is 384 bytes anyway)
A  = g^a mod N
u  = H( PAD(A) ‖ PAD(B) )
x  = H( s ‖ H( I ‖ ":" ‖ P ) )             (s = the 16 salt bytes exactly as received)
S  = (B − k·v)^(a + u·x) mod N,  v = g^x mod N
K  = H( S )                                (S minimal length)
M1 = H( (H(N) XOR H(g)) ‖ H(I) ‖ s ‖ A ‖ B ‖ K )   (A, B minimal; H(g) of the single byte 05)
M2 = H( A ‖ M1 ‖ K )
```

srptools also raises an error if `B mod N == 0` [V] `common.py:process`. Do the same.

Constants for unit tests [D]: computed from RFC 5054's defining formula for N, which matches the RFC's printed first line `FFFFFFFF FFFFFFFF C90FDAA2 2168C234 C4C6628B 80DC1CD1 29024E08…` and ends in `FFFFFFFFFFFFFFFF`.

```
sha256(N as 384 bytes) = 48cf8b092fbce4359d9871abf74f98e25b6163379eaa15cd9087e800c6d1c55c   (checks a pasted N)
H(N) XOR H(g)          = b3d63ef6aafb2e9796dae006fe60f20e5326fe1e1c52a5021eb21747ca33dfea8ff203bd45a2544395d73d19899c174a683c9e783296dd1693ebc71cf5a53da3
H("Pair-Setup")        = cd3fa890ac891aa9a9d23346f1e4f698b01240ad810cf029d5d57fc79f1b1fc4e2c40862dfb3828ed2c58aa80f678a45a7f4d78b9c4ac33fdc5546f2a10430b3
k                      = a9c2e2559bf0ebb53f0cbbf62282906bede7f2182f00678211fbd5bde5b285033a4993503b87397f9be5ec02080fedbc0835587ad039060879b8621e8c3659e0
```

`k` equals the constant hard-coded by aiohomekit (Home Assistant's HomeKit client, `aiohomekit/crypto/srp.py` at sources.debian.org), which cross-checks the padding of g [V]. Both 64-byte hashes start with a non-zero byte, so their "minimal" form is the full 64 bytes.

**Leading-zero rule.** srptools hashes A, B and S at minimal length. aiohomekit hashes A and S padded to 384 bytes and B exactly as received [V]. The two agree unless a value starts with a 0x00 byte (≈1/256 each); then one of them computes a different M1 and the box answers M4 with Error=Authentication, which looks like a wrong PIN. Both values are under the client's control, because `a` is chosen after B arrives. [I, mathematically sound]:
- After receiving M2, draw `a` until **A ≥ 2^3064 and S ≥ 2^3064**, so both have a non-zero top byte. Then padded and minimal forms are identical.
- Send A as 384 bytes (pyatv sends `unhexlify(session.public)`, minimal length).
- Hash B **exactly as received** in M2.

**M4 check.** pyatv never checks the box's M4 proof: `step2` compares its own expected M2 with itself, and the received proof is only logged [V] `hap_srp.py:step2`, `auth.py:finish_pairing`. The Lua client should compare M4's Proof with `M2 = H(A ‖ M1 ‖ K)`, as aiohomekit does [V aiohomekit; I that the box's M2 uses that formula].

### 5.3 M5 and M6 key derivation and contents

HKDF here is RFC 5869 extract-then-expand, SHA-512, output length 32. Salt and info are the ASCII strings shown [V] `hap_srp.py:hkdf_expand`. The input key is `K` (64 bytes).

| Derived | salt | info |
|---|---|---|
| `encKey` (M5/M6 cipher) | `Pair-Setup-Encrypt-Salt` | `Pair-Setup-Encrypt-Info` |
| `iOSDeviceX` | `Pair-Setup-Controller-Sign-Salt` | `Pair-Setup-Controller-Sign-Info` |
| (box side) `AccessoryX` | `Pair-Setup-Accessory-Sign-Salt` | `Pair-Setup-Accessory-Sign-Info` |

Sources: [V] `hap_srp.py:step3`. AccessoryX: [V] modelled in `companion/server_auth.py:_m5_setup`.

**M5** [V] `hap_srp.py:step3`:
- New Ed25519 key pair (`ltsk` = 32-byte seed, `LTPKc` = public).
- `pairing_id` = `str(uuid4())` as 36 ASCII bytes. pyatv reuses the stored `client_id` when credentials already exist [V] `protocol.py:start`.
- Signature: `sig = Ed25519.sign(ltsk, iOSDeviceX ‖ pairing_id ‖ LTPKc)`.
- Inner TLV, in this order: Identifier = pairing_id, PublicKey = LTPKc, Signature = sig, **Name (0x11) = OPACK `{"name": <display name>}`**. pyatv uses "pyatv" by default [V] `pairing.py:__init__`. [D] `{"name":"Control4"}` encodes as `e1446e616d6548436f6e74726f6c34`.
- `EncryptedData` = ChaCha20-Poly1305(encKey, nonce = `00000000` ‖ ASCII `"PS-Msg05"`, **no AAD**), ciphertext ‖ tag [V] `chacha20.py` (an 8-byte nonce is left-padded with 4 zero bytes, `_pad_nonce`).
- An iPhone puts more in tag 17 (altIRK, accountID, model, wifiMAC, mac); pyatv sends only `name` [V docs §M5].

**M6** [V] `hap_srp.py:step4`:
- Decrypt EncryptedData with encKey, nonce `00000000` ‖ `"PS-Msg06"`.
- The inner TLV holds Identifier (= **atv_id**), PublicKey (= **ltpk**, 32 bytes), Signature, and (in pyatv's model of the box) tag 17 OPACK device info.
- pyatv **does not verify the signature** [V] ("TODO: verify signature here"). The Lua client may verify `Ed25519.verify(ltpk, AccessoryX ‖ atv_id ‖ ltpk, sig)` [I that the box signs exactly this; HAP standard and pyatv's server model].

### 5.4 What is stored afterwards

pyatv stores one string, `hex(ltpk):hex(ltsk):hex(atv_id):hex(client_id)` [V] `hap_pairing.py:HapCredentials.__str__`, `parse_credentials`. All four values must be non-empty for HAP-type credentials [V] `_get_auth_type`.

| Value | Size | Origin |
|---|---|---|
| ltpk | 32 B | box's Ed25519 public key (M6) |
| ltsk | 32 B | our Ed25519 private seed |
| atv_id | as received | box's pairing identifier (M6) |
| client_id | 36 B | our pairing id, ASCII UUID |

The driver also stores:
- the `_i`/rp id (§7.4);
- the box's `rpMRtID`;
- the last address and port.

Storage [V] `api/26.5_persistence/_4-PersistSetValue.md`, `_3-PersistGetValue.md`:
- Use `C4:PersistSetValue(name, value, true)` (encrypted flag) and `C4:PersistGetValue(name, true)`, available from OS 2.10.
- Store **hex strings**. `PersistData` warns binary data may not survive [V] `api/22_miscellaneous/_5-PersistData_Table.md`; I apply the same caution to `PersistSetValue` [I].
- Never put these values in a Composer property (design.md §3.5).

---

## 6. Pair-verify (M1–M4), on every connect

Code path [V]:
- `companion/auth.py:CompanionPairVerifyProcedure.verify_credentials`
- `hap_srp.py:initialize/verify1/verify2`

### 6.1 Messages

| Msg | Frame | OPACK dict | `_pd` TLV |
|---|---|---|---|
| M1 → | PV_Start 0x05 | `_pd`, `_auTy`=4, `_x` | SeqNo=01, PublicKey = fresh X25519 public (32) |
| M2 ← | PV_Next 0x06 | `_pd` | SeqNo=02, PublicKey = box X25519 public (32), EncryptedData |
| M3 → | PV_Next | `_pd`, `_x` (no `_auTy`) | SeqNo=03, EncryptedData |
| M4 ← | PV_Next | `_pd` | SeqNo=04 (docs capture: `06000009e1435f706473060104`) — or Error |

Sources: [V] `auth.py:verify_credentials`, docs §Verification.

### 6.2 Steps

1. `shared = X25519(our_eph_priv, box_eph_pub)` [V] `verify1`.
2. `pvKey = HKDF-SHA512(salt "Pair-Verify-Encrypt-Salt", info "Pair-Verify-Encrypt-Info", shared)`, 32 bytes [V].
3. Decrypt M2 EncryptedData with pvKey, nonce `00000000` ‖ `"PV-Msg02"`, no AAD. The inner TLV holds Identifier and Signature [V].
4. **Check** that Identifier equals the stored `atv_id`, otherwise fail ("incorrect device response") [V].
5. **Check** `Ed25519.verify(ltpk, box_eph_pub ‖ Identifier ‖ our_eph_pub, Signature)`, otherwise fail ("signature error") [V].
6. Signature for M3: `Ed25519.sign(ltsk, our_eph_pub ‖ client_id ‖ box_eph_pub)` [V].
7. Inner TLV: Identifier = client_id, Signature. Encrypt it with pvKey, nonce `00000000` ‖ `"PV-Msg03"`, and send as M3 [V].
8. Wait for M4. **pyatv does not check M4** ("TODO: check status code") [V] `verify_credentials`. The Lua client should: an Error item in M4 means the pairing was refused (§8.2) [I].
9. Derive the session keys (§2.3) from `shared`: out = HKDF(salt "", info "ClientEncrypt-main"), in = HKDF(salt "", info "ServerEncrypt-main") [V] `verify2`, `protocol.py:_setup_encryption`.

Notes:
- **Empty HKDF salt.** HMAC zero-pads its key, so an empty salt gives the same result as 64 zero bytes [D, asserted]. Use 64 zero bytes if `C4:HMAC` refuses an empty key.
- An error item in **M2** is raised by pyatv as `AuthenticationError` [V] `auth.py:_get_pairing_data`.

### 6.3 Key schedule summary

```
pair-setup:  K = SHA512(S) ─┬─ HKDF(Pair-Setup-Encrypt-Salt/Info)            → M5/M6 key
                            ├─ HKDF(Pair-Setup-Controller-Sign-Salt/Info)    → iOSDeviceX
                            └─ HKDF(Pair-Setup-Accessory-Sign-Salt/Info)     → AccessoryX (box)
pair-verify: shared = X25519 ─┬─ HKDF(Pair-Verify-Encrypt-Salt/Info) → M2/M3 key
                              ├─ HKDF("", "ClientEncrypt-main")     → session key, client→box
                              └─ HKDF("", "ServerEncrypt-main")     → session key, box→client
```

### 6.4 Complete pair-verify test vector [D]

All keys are invented. The ids are 36-byte ASCII UUIDs.

| Item | Value |
|---|---|
| client X25519 priv | `11`×32 → pub `7b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13` |
| box X25519 priv | `22`×32 → pub `0faa684ed28867b97f4a6a2dee5df8ce974e76b7018e3f22a1c4cf2678570f20` |
| shared | `9e004098efc091d4ec2663b4e9f5cfd4d7064571690b4bea97ab146ab9f35056` |
| pvKey | `1629fe1ca955c6333ffcf020cfdfd64e51dd42dfdc22c5801a0e700eabb0566c` |
| box Ed25519 seed | `44`×32 → ltpk `d759793bbc13a2819a827c76adb6fba8a49aee007f49f2d0992d99b825ad2c48` |
| atv_id | `"00000000-0000-4000-8000-0000000000AA"` |
| M2 nonce | `0000000050562d4d73673032` |
| M2 EncryptedData | `5529a213720ed3897ec65c37fe3b1d1fdbb74d34b361847195a3f560f0106f36ff2abfd2b4b00cd9af8174478c123568a4495d584d7a54161bc50ad79ee501bbf80f5bc027fe4b4069e1bce045ccb7c3074566b7d22027da244ac96e271fdadc2e2e6ca2ee8d4021ec09b966611286dadbc31dec9351d965` |
| client Ed25519 seed (ltsk) | `33`×32 → pub `17cb79fb2b4120f2b1ec65e4198d6e08b28e813feb01e4a400839b85e18080ce` |
| client_id | `"00000000-0000-4000-8000-000000000001"` |
| M3 inner TLV | `012430303030303030302d303030302d343030302d383030302d3030303030303030303030310a4039cf026a254de74390e977b29d47eb00fc973ae315323962ce12b9f6eca84f6c986d7b848999323d986a3b9a73020bfbce1efc26df27d5ae4d2fe320b2f07f0b` |
| M3 EncryptedData | `70b4b0077b83dcbaa7873120f1c43807aefcde1a81627e92abc5330b335faadd66c6a28d9bc168389414ebbd1707a787ed85a4ba42075dc0486d9216ed37c35412cd827ebacee352eaf7f23f4ee3d6d420ebe5223c05a246b456ebeeef15e5b8bc2f072fa57fbe8e474b830c73998f516d2c952fd754f9fb` |
| ClientEncrypt-main | `c9cb850031c1b0a4b20c44cf724478c78b34011fd99b77c5dc674dc8dca0b8b9` |
| ServerEncrypt-main | `5c018d30cbfb30859a8c94e7decce9efc96948c82db2bcc64dfe7982dbcc3b42` |

[D] PV M1 for client pub `000102…1f` with xid 0x0100:
```
05000039 e3 435f7064 91 25 060101 0320 000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f 455f61755479 0c 425f78 310001
```

---

## 7. The session after verify

### 7.1 Envelope

Every session message is one E_OPACK dict [V] `api.py:_send_command/_send_event`, `protocol.py:_handle_opack`, docs §E_OPACK.

| Key | Meaning |
|---|---|
| `_i` | message or event name (string) |
| `_t` | 1 = event, 2 = request, 3 = response (integer) |
| `_c` | content dict (may be missing in errors) |
| `_x` | transaction id (integer) |
| `_em`, `_ec`, `_ed` | error message, code, domain (responses only) |

Dispatch of what the box sends [V] `protocol.py:_handle_opack`:
- **`_t`=1** → event, handled by `_i` with `_c`.
- **`_t`=3** → response, matched to a pending request by `_x`; with no match it is dropped.
- **Anything else**, including a request from the box (`_t`=2), is logged and **ignored, never answered**.

### 7.2 Transaction ids

- The start value is random in 0..65536. It goes up by 1 for **every** message sent, requests and events alike, and auth frames on the same connection share the counter [V] `protocol.py:__init__`, `exchange_opack`, `send_opack`.
- Lua: start at a random 0..65535, restart the count on each new connection, keep it below 2^31.
- A response's `_x` may come back in any integer width. Compare by value.

**Timeouts.** Every request waits **5 s** for its response [V] `protocol.py:DEFAULT_TIMEOUT`. Requests are awaited one at a time in pyatv's connect sequence. Events (`_interest`, `_hidT`) get no response and are not awaited [V] `api.py:_send_event`.

### 7.3 Connect sequence (the exact order pyatv uses)

[V] `api.py:CompanionAPI.connect`, then `companion/__init__.py:CompanionPower.initialize` (called by `setup()._connect`):

| # | Message | Kind | On error |
|---|---|---|---|
| 1 | pair-verify M1–M4, then encryption on | auth | connect fails |
| 2 | `_systemInfo` | request | connect fails |
| 3 | `_touchStart` `{_height:1000.0, _tFl:0, _width:1000.0}` | request | connect fails |
| 4 | `_sessionStart` `{_srvT:"com.apple.tvremoteservices", _sid:<random u32>}` → response `_c._sid` | request | connect fails |
| 5 | `TVRCSessionStart` `{ProtocolVersionKey:"1.2"}` | request | **ignored** (older boxes answer with an error) |
| 6 | `_tiStart` `{}` | request | connect fails |
| 7 | `_interest` `{_regEvents:["_iMC"]}` | event | — |
| 8 | `FetchAttentionState` `{}` → `_c.state` | request | **ignored**: state stays Unknown until a push |
| 9 | `_interest` `{_regEvents:["SystemStatus"]}` | event | — |
| 10 | `_interest` `{_regEvents:["TVSystemStatus"]}` | event | — |

What is needed for power [I]:
- Steps 2, 4, 5, 8, 9 and 10 matter for power. Step 2 must carry a non-null `_i` (§7.4).
- `_sessionStart` is described as required before some commands work ("Some commands will not work until a session has been started", docs §Sessions), so keep it before any `_hidC`.
- Steps 3, 6 and 7 are not needed for power. Keep them in v1 so the driver stays on the sequence pyatv has verified, and let the prototype check whether dropping them changes anything (§10).
- The xids in §3.4 follow this order.

### 7.4 `_systemInfo` (request) — all fields pyatv sends

[V] `api.py:CompanionAPI.system_info`; defaults from `settings.py`.

| Key | Value pyatv sends | OPACK | Our value [I unless noted] |
|---|---|---|---|
| `_bf` | 0 | `08` | same |
| `_cf` | 512 | `31 0002` | same |
| `_clFl` | 128 | `30 80` | same |
| `_i` | `info.rp_id`; if empty, `info.device_id` without colons, lower case. rp_id defaults to **6 random bytes as 12 lower-case hex characters, generated once per device and stored** [V] `settings.py:InfoSettings.rp_id`, `fill_missing_rp_id`. | string | generate once, persist, reuse on every connect |
| `_idsID` | `creds.client_id`, the **bytes** of the pairing id | data `91 24 …` | the stored client_id, sent as data (the docs show an iPhone sending a string; pyatv sends bytes) |
| `_pubID` | `info.device_id`, default `"FF:70:79:61:74:76"` | string | same format; a per-install value is fine |
| `_sf` | 256 | `31 0001` | same |
| `_sv` | `"170.18"` | string | same |
| `model` | `"iPhone10,6"` (default `info.model`) | string | keep (stays on the verified path) |
| `name` | `"pyatv"` (default `info.name`) | string | the driver's name |

Why `_i` matters [V]:
- pyatv's comment: "A null `_i` stops the device from pushing TVSystemStatus (power state) events" [V] `api.py:system_info`. The docs say the same for SystemStatus/TVSystemStatus [V] `protocols.md` §Events.
- History: until pyatv 0.16.1 every pyatv client sent the fixed `"cafecafecafe"`. tvOS 18.4 closed those connections within milliseconds. Commit 607c5e0c ("companion: Use static id for _i in _systemInfo", 0.16.1, issue #2656) switched to the per-device random id [V: the commit diff on github.com; issue #2656 read on github.com].
- So "static `_i`" means stable for our installation, not one shared constant.
- The response's content is not used. On one Apple TV 4K (3rd gen) it carried a `_msSt` field [I, issue #2656].

### 7.5 `_sessionStart` and `_sessionStop`

- Request `_c` = `{_srvT: "com.apple.tvremoteservices", _sid: local}`, where local is a random 32-bit value [V] `api.py:_session_start`.
- Response `_c._sid` = remote. Combined sid = `remote << 32 | local` (64-bit; see §3.3).
- `_sessionStop` sends `{_srvT, _sid: combined}` [V] `_session_stop`.

### 7.6 `FetchAttentionState`

- Request `_c` = `{}`. Response `_c` = `{state: n}` [V] `api.py:fetch_attention_state`.
- pyatv's comment says tvOS does not answer it "until a TV Remote Client session is registered with the tvremoted process", hence `TVRCSessionStart` [V] `api.py:_tv_rc_session_start`.
- Newer tvOS answers `No request handler` [V comment in `CompanionPower.initialize`].
- One Apple TV 4K (3rd gen) on tvOS 26.5 **did not answer at all**: pyatv timed out and the connection was then lost [I, issue #2656 comment].
- Treat a timeout or error as "state unknown" and keep the connection.

### 7.7 `_interest` (subscription)

- Sent as an **event**: `_t`=1, `_c` = `{_regEvents: [<name>]}`. Unsubscribe with `{_deregEvents: [<name>]}`. One name per message, as pyatv does [V] `api.py:subscribe_event/unsubscribe_event`.
- **No response** [V docs]. pyatv's fake device pushes `_iMC` at once [V fake]. Whether the real box pushes the current SystemStatus at once is unknown → §10.

### 7.8 Power events and their values

- Events named **`SystemStatus`** and **`TVSystemStatus`**, `_t`=1. pyatv sends both through the same handler, reading `int(_c["state"])` [V] `CompanionPower.initialize`, `_handle_system_status_update`.
- The docs' example event is `{'_i':'SystemStatus','_x':798413326,'_c':{'state':3},'_t':1}` [V].
- That TVSystemStatus has the same `_c` shape is [I]: pyatv parses it identically.
- Event `_x` values mean nothing to us.

| `state` | Name | Power | Mark |
|---|---|---|---|
| 1 | Asleep | **Off** | [V] `api.py:SystemStatus`, `CompanionPower._system_status_to_power_state` |
| 2 | Screensaver | On | [V] |
| 3 | Awake | On | [V] |
| 4 | Idle | On ("not verified" per pyatv) | [V]/[I] |
| other | — | pyatv raises and logs, and the state stays as it was | [V] |

pyatv reports a change only when the *mapped* power state changes, so Screensaver↔Awake raises no event [V] `CompanionPower._update_power_state`. The driver should debounce on the mapped value in the same way, and log the raw value.

### 7.9 HID: Wake 13 and Sleep 12

- Request `_hidC`, `_c` = `{_hBtS: 1 (press) | 2 (release), _hidC: <code>}`. Response `{}` [V] `api.py:hid_command`.
- Codes [V] `api.py:HidCommand`:

| Code | Button | Code | Button |
|---|---|---|---|
| 1 | Up | 11 | Screensaver |
| 2 | Down | **12** | **Sleep** |
| 3 | Left | **13** | **Wake** |
| 4 | Right | 14 | PlayPause |
| 5 | Menu | 15 | ChannelIncrement |
| 6 | Select | 16 | ChannelDecrement |
| 7 | Home | 17 | Guide |
| 8 | VolumeUp | 18 | PageUp |
| 9 | VolumeDown | 19 | PageDown |
| 10 | Siri | | |

- **Wake and Sleep are sent as a single release, with no press**: `turn_on` → `hid_command(False, Wake)`, `turn_off` → `hid_command(False, Sleep)`, so `_hBtS`=2 [V] `companion/__init__.py:CompanionPower.turn_on/turn_off`. The docs' sleep example is also `{'_hBtS': 2, '_hidC': 12}` alone [V docs §_hidC], and pyatv's fake device acts on a release of 12 or 13 with no press [V fake `handle__hidc`].
- Other buttons go as press then release, awaited one after the other [V] `CompanionRemoteControl._press_button`.
- So: **Wake = one `_hidC {_hBtS:2,_hidC:13}`; Sleep = one `_hidC {_hBtS:2,_hidC:12}`**. Bytes in §3.4.
- An openHAB user on tvOS 26.5 needed 2–3 tries to wake a box in deep sleep [I, community.openhab.org thread 65397 page 22, July 2026] → §10.

### 7.10 Keep-alive, heartbeat, liveness

- **Companion has no keep-alive or heartbeat in pyatv.** MRP has a 30 s heartbeat and AirPlay v1 one of 25 s; Companion has neither [V] (grep of `pyatv/`: `heartbeat`/`keep_alive` only in `protocols/mrp/protocol.py` and `protocols/raop/protocols/airplayv1.py`). pyatv learns of a dead link only from the OS [V] `connection.py:connection_lost`.
- The Control4 TCP client can turn on OS keep-alive with `Option("keepalive", true)` [V]. Its probe interval is not documented, and Linux's default is hours [I].
- Forum reports say that on newer tvOS the box can **"silently stop its reports"** after hours while the connection stays up [I, openHAB thread page 19, July 2026], and that boxes in deep sleep have "periods of deafness" [I, page 22]. One binding moved to watching mDNS announcements to catch wake-ups quickly [I, page 22].
- So the driver needs a liveness rule (§10). In order of preference, under the polling rule:
  1. reconnect when the link drops;
  2. use `FetchAttentionState` as a rare probe if the box answers it after `TVRCSessionStart`, since any reply, even an `_em` error, proves the link is alive;
  3. otherwise a slow periodic reconnect.

  Pick the cadence after the capture.

### 7.11 Clean disconnect

pyatv sends, in this order [V] `api.py:CompanionAPI.disconnect`; errors are ignored:
1. `_interest {_deregEvents:[e]}` for each subscribed event
2. `_sessionStop`
3. `_touchStop {_i:1}`
4. `_tiStop {}`
5. close the TCP connection

Do this on driver removal and update. On a network error, just close.

---

## 8. What errors look like

### 8.1 Pairing (pair-setup)

- Any TLV **Error (0x07)** in a pairing response is fatal. pyatv raises `AuthenticationError` with text such as `SeqNo=M4, Error=Authentication` [V] `auth.py:_get_pairing_data`, `hap_tlv8.py:stringify`.
- A response with no `_pd`, or with `_em`, fails as well [V] `_get_pairing_data`, `protocol.py:_exchange_generic_opack`.

| Case | What arrives | Mark |
|---|---|---|
| Wrong PIN | M4 = `{_pd: SeqNo=04, Error=02 (Authentication)}`. [D] frame: `0400000c e1435f706476 060104 070102`. A leading-zero mismatch (§5.2) looks the same. | pyatv server model `server_auth.py:_m3_setup` [V]; real box [I] |
| Too many attempts | Error=05 (MaxTries), or Error=03 (BackOff) with **BackOff (0x08)** = seconds to wait, LE. [D] example TLV `060102 070103 08021e00` (30 s). Wait that long before offering pairing again. | codes [V] `ErrorCode`; the box's thresholds [I] |
| Another pairing in progress | Error=07 (Busy) | [I] |
| Box refuses new pairings | Error=06 (Unavailable) or 04 (MaxPeers) | [I] |
| Pairing disabled by Allow Access | `rpFl & 0x04` in mDNS (check this *before* pairing). Whether M1 is then refused or the PIN simply never appears is [I]. | [V] `service_info` |
| PIN never entered | No client-side timeout between M2 and M3 in pyatv. Whether the box has one is [I]. | [V] |

### 8.2 Pair-verify (every connect)

| Case | What happens |
|---|---|
| Pairing removed on the Apple TV, or box reset | The box answers M2 or M4 with an Error item, presumably 02 Authentication, or closes the connection [I]. pyatv catches an M2 error [V] but not an M4 error [V]; its next request then fails. **Driver:** a pair-verify error means "Not paired" in Composer. Stop reconnecting, do not hammer the box, and wait for the owner to re-pair. |
| Box replaced, same address | The M2 Identifier ≠ the stored atv_id → fail [V] `verify1`. `rpMRtID` also changes [I]. Same handling as above. |
| Signature fails | "signature error" [V]. Same handling. |

### 8.3 Session (E_OPACK)

- An error response is a `_t`=3 message with `_em` (text), `_ec` (code), `_ed` (domain). Example: `"No request handler"`, `58822`, `"RPErrorDomain"` [V docs §E_OPACK; fake `send_error`].
- pyatv treats any response carrying `_em` as a failed command [V] `_exchange_generic_opack`.
- No response within 5 s is a timeout [V].
- The connection can be closed by the box at any time: right after connect on tvOS 18.4 with a bad `_i` [V issue #2656], and possibly when it sleeps [I]. Reconnect as in design.md §3.3.

---

## 9. Is AirPlay pairing needed for power state? (pyatv trace)

**Answer for pyatv 0.18.0: no. Power state comes from Companion alone when Companion credentials exist.** The trace [V]:

1. `core/facade.py:FacadePower.OVERRIDE_PRIORITIES` = [Companion, MRP, DMAP, AirPlay, RAOP], with the comment "Generally favor Companion as it implements power better than MRP".
2. `FacadePower.power_state` relays to the first registered protocol whose class overrides `power_state` (`core/relayer.py:Relayer._find_instance`). `CompanionPower` overrides it, so Companion's value is returned whenever Companion is connected, even when it is Unknown.
3. `FacadeAppleTV.connect` attaches the power *listener* only to `Relayer.main_instance`, which is Companion when it is present.
4. `companion/__init__.py:setup` needs only Companion credentials, and `CompanionPower` refers to nothing outside `CompanionAPI`.
5. AirPlay itself has no Power interface. Power from AirPlay comes only through the **MRP tunnel**: `protocols/airplay/__init__.py:_create_mrp_tunnel_data` → `protocols/mrp/__init__.py:MrpPower`. MrpPower derives On/Off from `logicalDeviceCount` in MRP DeviceInfo (≥1 = On), which is the output-device count design.md §2 rejects.

Why the handoff says "pair AirPlay too" [I, history]:
- Before **0.16.1** ("favor companion protocol for power state", 93707a9d [V CHANGES.md]), MRP came first, and MRP over AirPlay needs AirPlay credentials.
- Until 0.16.1, Companion also sent `_i`="cafecafecafe" (§7.4), which tvOS 18.4+ rejected. On those tvOS versions the only working power source was MRP, which only worked with AirPlay paired.
- Forum posts saying "with only Companion credentials power_state fails; pair AirPlay" fit that era. I could not re-find the specific post the handoff cites (openHAB thread page 19 no longer shows it).

Consequences for us:
- The Lua driver needs **only Companion**.
- For the prototype, pair and connect **Companion only** (atvremote `--protocol companion`). An AirPlay pairing makes pyatv open an MRP tunnel as well; that changes what the box sees, and it is not what the Lua driver will do. Pair AirPlay separately only to *compare* MRP's power against Companion's.

---

## 10. Must be captured from the real box (pyatv prototype, Companion only)

1. **Discovery.** Does the box answer a legacy unicast PTR query (source port ≠ 5353) sent to its own IP? Does it answer the multicast-addressed variant? Do the answers differ when it is Awake, Asleep and in deep sleep (does a sleep proxy answer for it, with port 0)? The Companion port, whether it changes across reboots and sleeps, and `rpFl`/`rpMRtID`.
2. **Does connecting (TCP + pair-verify) to a sleeping box wake it** or turn on the TV? One openHAB log shows a Companion connect to a sleeping box reporting "Initial power state is Off" [I], so it may not.
3. **`FetchAttentionState`** after `TVRCSessionStart` on this tvOS: answered, `No request handler`, or silence (and does silence drop the connection)?
4. **Subscriptions.** Is the current state pushed at once after `_interest`? Which of `SystemStatus` and `TVSystemStatus` arrive, with what `_c`, and do both arrive for one change?
5. **Event timing** for remote wake, remote sleep, Sleep After, screensaver start and stop, and the stock driver's Menu tap. Any flapping?
6. **Connection lifetime.** Does the box close the TCP connection when it sleeps or deep-sleeps? How long does an idle connection last? Does it send NoOp frames? Do pushes stop after hours with the link still up?
7. **Wake/Sleep HID.** Does a release-only `_hidC` 13/12 always work, including from deep sleep? Does it need `_sessionStart` first?
8. Does dropping `_touchStart`, `_tiStart` and `_iMC` change anything?
9. **Pairing.** The exact M2 (tag 0x1B, `_pwTy`), M6 contents (tag 17), the atv_id format, and how long the box waits for M3. Optionally, one deliberate wrong PIN to see the error and any BackOff (only with the owner's agreement).

## Sources

- pyatv 0.18.0 source, `local/ref/pyatv/` (files cited inline); `docs/documentation/protocols.md` §Companion Link; `CHANGES.md`.
- pyatv commit 607c5e0c diff and issue #2656, github.com/postlund/pyatv.
- srptools 1.0.1 (`context.py`, `common.py`, `utils.py`, `constants.py`) and aiohomekit 3.2.1 `crypto/srp.py`, sources.debian.org.
- RFC 6762 §5.4, 5.5, 6.7, 11, 18; RFC 5054 Appendix A (rfc-editor.org).
- Control4 DriverWorks API (`~/c4-tools/reference/docs-driverworks-api/source/includes/`): 14_lua_tcp_client/*, 32_serial_network_device/_1, _8, _15, _18, _20, _23, _25, _27; 33_server_sockets/_2, _5, _6; 26.5_persistence/_3, _4; 22_miscellaneous/_5. Fundamentals: 11_connections/_7-USERDATAGRAMPROTOCOL.md. Snap One `drivers-common-public/module/ssdp.lua` (read only, pattern described, nothing copied).
- openHAB community thread "Binding for Apple-TV" (65397), pages 19 and 22, for the forum reports marked [I].
