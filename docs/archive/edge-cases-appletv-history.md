# edge-cases-appletv: history moved out of `edge-cases-appletv.md`

Moved from [`edge-cases-appletv.md`](../edge-cases-appletv.md) on 2026-12-08 to keep that contract under 40 KB; current decisions stay there. Nothing here is a current rule.

## 6. Decisions for the owner

Numbering continues after the sibling's Q15; each becomes an issue labelled
`question`.

- **Q16 (N3, G8).** While the box is awake, one liveness request a minute
  (recommended; a stall is noticed within about 2 min), or faster (DTI's
  driver notices in about 16 s)? Nothing while it sleeps.
- **Q17 (N3, N5).** Is this Apple TV the home's active home hub, and is there
  a HomePod or another Apple TV in the house (sleep proxies)? Facts, not
  choices; they predict whether the connection survives sleep.
- **Q18 (N7, N8).** Ethernet with a DHCP reservation for the box
  (recommended), or as it is?
- **Q19 (T18).** May the VM prototype hold one connection to the box
  overnight after the 2026-12-05 session, sending nothing while the box
  sleeps and never reconnecting while it sleeps?
- **Q20 (N10).** After T18: if the box drops Companion whenever it sleeps,
  should a wake seen right after the box reappears count (the sibling's L4
  exception), knowing a restart looks the same?

## 7. Tests for 2026-12-05

Only when the owner says the room is free; one ask at a time, wait for done,
next. Each test restores the state it found; none waits more than about a
minute. The prototype on the VM (192.0.2.7) connects **Companion only** (no
AirPlay credentials loaded: an AirPlay or MRP connection may be what wakes a
box, N4), uses its own pairing and its own random `_i`, and logs every frame
with milliseconds. Scans are multicast only, never pyatv's `--scan-hosts`,
which knocks ports (N4).

| # | Found | The one step (who) | What it measures | Restores | Cases |
| --- | --- | --- | --- | --- | --- |
| T1 | as found | Read settings, one screen per ask (owner): About (model, tvOS), Sleep After, Screen Saver ▸ Start After, AirPlay and Apple Home ▸ Allow Access and Room, Remotes and Devices ▸ Home Theater Control (CEC, Volume Control) and Remote App and Devices (entries), Network (Ethernet or Wi-Fi), Software Updates ▸ Automatically Update, the remote (silver with Power?); Home on the phone: Home Hubs | Q4 to Q7, Q17, Q18; inputs to P3, P4, P13, B2 | nothing changed | P3, P4, P13, N7, B2 |
| T2 | asleep since the night (as found) | mDNS look, multicast only (VM) | port, `rpFl`, `rpMRtID`, `rpVr`, `rpMd`; any port-0 answers (deep sleep, a proxy) | nothing sent to the box | N5, N8, N9, B5 |
| T3 | asleep | Pair Companion only (owner wakes the box with the TV button, reads the PIN) | the PIN flow; the name as listed on the box | box left awake: the session's working state | B4 |
| T4 | awake | Connect: `_systemInfo`, `_sessionStart`, `TVRCSessionStart`, `_interest` (both events), one `FetchAttentionState`, then a second one and a NoOp frame (VM) | replies and their `_em`; `_osV`, `model`; whether a push follows `_interest` unasked; which event names arrive; which cheap request is answered (the probe, N3) | stays connected, awake | N1, N3, N12, P9 |
| T5 | awake | HID Screensaver (11) from the prototype (VM); then one clickpad press (owner) | pushes 2 then 3, delays | awake | P6 |
| T6 | awake | Sleep with the remote: hold TV ▸ Power Off (owner); watch 60 s; restore: TV button (owner) | Asleep and Awake pushes, counts, delays, flaps; connection still open at +60 s; whether the TV or receiver followed | awake | P1, P2, P10, N2, N3 |
| T7 | awake | HID Sleep (12), and after the Asleep push HID Wake (13) (VM) | echo delays and flaps; side effects on the TV or receiver (sibling K8) | awake | P15, G5 |
| T8 | awake | **Connect while asleep**: HID Sleep; after the push, the prototype disconnects; 20 s; reconnect without `FetchAttentionState`; watch 30 s; then one `FetchAttentionState`; watch 20 s (VM; owner says if anything lit up) | does a Companion-only connect, or one request, wake a sleeping box | HID Wake if still asleep | N3, N4, rule 3 |
| T9 | awake | HID Sleep (VM); then the stock driver's Menu command on 9001 (Windows session) | does the stock Menu wake it, and the push's delay (sibling K6a from the box's side) | awake | P11 |
| T10 | awake | Open the iPhone Control Center remote for this Apple TV, wait 10 s, close it (owner) | does our connection close | nothing | N11 |
| T11 | awake | *Optional, silver remote only*: one short press of Power (owner); restore: one more press | any push; TV or receiver state | as found | P3 |
| T12 | awake | *Optional*: HID Sleep (VM); one clickpad press (owner) | does the clickpad wake it | awake | P1 |
| T13 | awake, room off | *Optional, only if T1 shows CEC on*: HID Sleep (VM); the Windows session selects another source in the room; then Room Off | does a Control4 power-on wake the box | room off, then HID Wake | P13 |
| T14 | awake | *Optional, Ethernet only*: cable out 20 s, back in (owner) | close kind and detection time; reconnect; the first reading | cable in | N6 |
| T15 | awake | *Optional*: Settings ▸ System ▸ Restart (owner) | close kind, downtime, port before and after, the first reading after boot, whether the TV turned on | awake | B1, N9, N10 |
| T16 | awake | *Optional*: pair a throwaway identity (owner reads a PIN), remove it in Remote App and Devices (owner), reconnect it (VM) | how a removed pairing is refused (M2 or M4 error, or a close); the main pairing still connects | the throwaway is gone | B4 |
| T17 | — | Put the box back as found at T2 (VM or owner) | — | as found | — |
| T18 | — | *Overnight, if the owner agrees (Q19)*: one passive connection; the probe only while awake; nothing and no reconnect while asleep (VM) | survival through real sleep, Sleep After and deep sleep; whether our session holds the screensaver or Sleep After off; how the box ends the connection | blocks nothing | P4, N2, N3, N5, N10 |

Parked, because no one-minute test exists: Sleep After and the Sleep Timer
(T18 catches a natural one), DHCP changes, tvOS updates, power loss, a replaced
or reset box, Allow Access changes, renames. The driver's own counters and
log measure them in production.

## Sources

- pyatv, cloned 2026-12-04: `pyatv/protocols/companion/__init__.py`,
  `api.py`, `connection.py`, `protocol.py`, `auth.py`; `pyatv/auth/hap_srp.py`,
  `hap_tlv8.py`; `pyatv/core/scan.py`, `mdns.py`; `pyatv/support/knock.py`,
  `net.py`; `pyatv/helpers.py`; `pyatv/settings.py`;
  `tests/fake_device/companion.py`; `docs/documentation/protocols.md`,
  `concepts.md`, `getting_started.md`, `atvremote.md`;
  `docs/support/faq.md`, `troubleshooting.md`; `CHANGES.md`.
- pyatv issues and pull requests: #2369 https://github.com/postlund/pyatv/issues/2369 ·
  #2598 https://github.com/postlund/pyatv/pull/2598 ·
  #2656 https://github.com/postlund/pyatv/issues/2656 ·
  #2823 https://github.com/postlund/pyatv/issues/2823 ·
  #2845 https://github.com/postlund/pyatv/issues/2845 ·
  #2855 https://github.com/postlund/pyatv/pull/2855 ·
  #2870 https://github.com/postlund/pyatv/pull/2870 ·
  #2960 https://github.com/postlund/pyatv/issues/2960
- Home Assistant: issue #184074 https://github.com/home-assistant/core/issues/184074 ·
  integration code https://github.com/home-assistant/core/blob/dev/homeassistant/components/apple_tv/__init__.py ·
  integration page https://www.home-assistant.io/integrations/apple_tv/
- Forums: https://community.home-assistant.io/t/apple-tv-ha-powerstate-toggles-3-times-when-turning-the-device-on-with-a-remote/407081 ·
  https://community.home-assistant.io/t/apple-tv-conecction-comes-and-goes-when-is-off/698766 ·
  https://community.home-assistant.io/t/need-some-apple-tv-magic/966096 ·
  https://community.openhab.org/t/binding-for-apple-tv/65397?page=19 (also
  pages 20 and 22) · https://community.homey.app/t/app-pro-apple-tv-homepod/147663?page=21
- Apple: turn on or off https://support.apple.com/guide/tv/atvb7a7550e3/tvos ·
  screen saver https://support.apple.com/guide/tv/atvbfa999b99/tvos ·
  Home Theater Control https://support.apple.com/guide/tv/atvbbe2477c9/tvos ·
  Control Center https://support.apple.com/guide/tv/atvb18c04fc0/tvos ·
  update https://support.apple.com/108414 · home hub https://support.apple.com/102557
- DTI Automation's driver: https://drivercentral.io/platforms/control4-drivers/audio-video/apple-tv/
- Snap One status: https://status.snapone.com/incidents/fm3v9hwhp32j
- Bonjour Sleep Proxy: https://en.wikipedia.org/wiki/Bonjour_Sleep_Proxy ·
  Tailscale's Apple TV page https://tailscale.com/docs/reference/troubleshooting/apple/cant-access-appletv
- DriverWorks API (local): `14_lua_tcp_client/_7-OnDisconnect.md`, `_8-OnError.md`,
  `_11-Option.md`; `32_serial_network_device/_7-GetDeviceMAC.md`,
  `_22-SendWOL.md`, `_23-NetConnect.md`.
