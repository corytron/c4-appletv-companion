# Sleep after an AirPlay session that woke the Apple TV (#68)

The contract of the "Sleep After AirPlay" rule: when an AirPlay session (a
video cast from a phone, an extended or mirrored Mac desktop) woke a
sleeping Apple TV, the end of that session puts the box back to sleep after
a short wait, and the room follows it off by the existing sleep rule. When
the box was already awake when the session began, nothing changes: the box
stays at its home screen, as before.

## 1. The owner's decisions (2026-12-08, #68)

- The wait after the end is 20 s. Within it, a new AirPlay session, an app
  opened on the Apple TV or playback from an app cancels the sleep.
- Only a session that began on a sleeping box counts.
- A cast is told apart from an app by the box's AirPlay record, asked once
  per moment the box's own events say something changed; no polling.
- The main case is an extended Mac desktop; a video cast and its pause must
  also behave.

## 2. What the box reports (captures of 2026-12-08, #68 comments)

All three captures are from the office box (Apple TV 4K 1st gen, tvOS
26.6.1) over a Companion-only pyatv connection, with an mDNS sampler.

| Moment | Companion events | AirPlay TXT `flags` |
|---|---|---|
| Video cast, start (box asleep) | the phone's connect wakes the box ~17 s before playback; at playback `_iMC` `_mcF` nonzero (63; 15 and 1587 in a second cast), `MediaControlStatus`, `NowPlayingInfo` ×4, `SupportedActions` | 0x18644 → 0x38644 (bit 0x20000) |
| Video cast, pause | `NowPlayingInfo` only; `_mcF` unchanged | 0x20000 stays; 0x100000 clears |
| Video cast, end | `_mcF` 0, `MediaControlStatus` 0, `NowPlayingInfo`, then `SupportedActions` ×4–5 within 0.6 s | back to 0x18644 within 1–3 s |
| Extended desktop, start (box asleep) | `NowPlayingInfo` ×4 about 5 s before the Awake, `SupportedActions` ×2; `_mcF` stays 0 | 0x38644 |
| Extended desktop, end | `NowPlayingInfo` ×4 and `SupportedActions` ×4 in the same second | back within ~2 s |
| Siri Remote wake | `PushSiriRemoteInfo` ×2 before the Awake | — |
| App opened, nothing played | `SupportedActions` ×3 within 1 s | — |
| Focus moved on the home screen | nothing | — |

The AirPlay record's `psi` is the Companion record's `rpMRtID` on all three
boxes of the house (two tvOS 27, one tvOS 26), so the driver finds its own
box's AirPlay record by the identity it already keeps. Bit 0x20000's meaning
is inferred from these captures (an AirPlay receiver session is active), not
from a published document. Answers with port 0 come from a sleep proxy and
once carried a stale value: only the box's own answer (a real port, a LAN
address) counts, as in discovery (`mdns.find`).

## 3. The rule

State kept by `atv/room.lua` (`cast` in the snapshot): nothing, `woke`,
`casting` or `ended`.

1. **Woke.** A pushed wake (asleep → awake, not on a first or reconnect
   reading) that is not Control4's (`wake_cause` "other") and with no
   `PushSiriRemoteInfo` within `C4_WAKE_WINDOW_MS` before it starts `woke`,
   when the setting is above 0 and Room Automation is On. A check is asked
   at once.
2. **A check** is one mDNS question for `_airplay._tcp.local`, sent
   `CHECK_DELAY_MS` (2 s) after the event that asked for it (the record
   changes 1 to 3 s after the box's events); asks meanwhile share it. Its
   answer is "session" (the box's record has bit 0x20000), "none" (the
   record without it) or nothing (no answer, or the question could not go
   out). A burst of events gives up to `CAST_CHECK_TRIES` (3) checks, 2 s
   apart: an answer that changes nothing (no answer, "session" while
   `casting`, "none" while `woke`) leads to the next try, so a record that
   lags the events is still read (review of #69).
3. **Woke → casting** on "session". `woke` lasts `CAST_START_WINDOW_MS`
   (60 s) from the wake: every box event inside it asks a check (a video
   cast sets the bit only at playback, ~17 s after the connect that woke
   the box, ~12 s after the Awake). Past it, or on a `PushSiriRemoteInfo`,
   it ends with nothing done. It also ends, with nothing done, when a
   "none" answers events none of which were media (`NowPlayingInfo`,
   `_iMC`, `MediaControlStatus`) in the last `CAST_END_MEDIA_MS` (10 s):
   every captured AirPlay start came with `NowPlayingInfo`, so only
   `SupportedActions` is an app opened; and when a person changes the
   room (roomsim, §7).
4. **Casting**: each box event (`NowPlayingInfo`, `SupportedActions`,
   `_iMC`, `MediaControlStatus`) asks a check. "none" → `ended` and the wait
   is armed: `Sleep After AirPlay (s)`. Unless events came since the
   session was seen and none of them media in the last 10 s: that is an
   end the driver missed (the record answered late or not at all) and then
   an app opened, so the state is cleared and the box stays on (roomsim).
5. **Ended**: events within `END_BURST_MS` (2 s) of the end are the end's
   own. A later event holds the wait and asks a check: "session" on any
   try of its round → `casting` again, the wait dropped (a new cast);
   "none" on the round's last try → the state cleared: someone opened
   something on the Apple TV (a new session's record can lag its events
   past the first try, roomsim). A `PushSiriRemoteInfo` does the same.
6. **The wait ends**: if the box is still awake, Room Automation On and the
   state still `ended`, the box is put to sleep (`send_box("sleep")`: the
   event "Put Apple TV To Sleep", Last Action "Put the Apple TV to sleep:
   the AirPlay session that woke it ended"). The pushed Asleep then runs
   the sleep rule: the room turns off after Room Off Delay if it is on the
   Apple TV, and is left alone on another source.
7. **Cleared** at any time by: the box asleep, the connection lost, Room
   Automation Off or the setting set to 0, a stop. A Room Off by a person
   is the existing rule's (Sleep At Room Off).

The box command is a box command, not a room command: it does not count
toward the room-command cap (EC4 F2), and it is never repeated
(`send_box`'s rule).

## 4. Edge cases

| Case | Behaviour |
|---|---|
| Box awake when the session begins | no `woke`: nothing at the end (owner) |
| Video paused on the phone | the bit stays set: still `casting` |
| Second cast within the wait | "session" → `casting`; the wait dropped |
| App opened or played after the end | "none" after the end burst → cleared, the box stays on |
| Remote picked up after the end (home screen only) | not visible (§2); the box sleeps after the wait. The room comes back with the remote or Control4 as after any sleep |
| Remote wake, then a cast within 60 s | `PushSiriRemoteInfo` before the wake: no `woke`. On a box that does not send it, the session counts as one that woke it |
| Control4 woke the box (room select) | `wake_cause` "control4": no `woke` |
| Room on another source when the wait ends | the box sleeps; the sleep rule leaves the room alone |
| The AirPlay question gets no answer | nothing changes; the next event asks again |
| Sleep proxy answer | ignored (port 0) |
| Audio-only AirPlay, screen mirroring of a phone | not captured; assumed to set the same bit (§2 is AirPlay's receiver state, not the media's) |
| Driver restarted during a session | the first reading is a baseline: no `woke`, nothing at the end |
| A new cast or the remote within 20 s of this rule's own sleep | a person's wake: `wake_guard` does not count this rule's sleep as Control4's (it does for a sleep after a Room Off), so the room comes on and a new session is followed (review of #69) |
| The room selects the Apple TV during the wait | the wait is dropped: someone wants the Apple TV (review of #69) |
| An app opened while a video cast still connects | `woke` ends on the app's "none": the person is using the box, nothing at the end (roomsim) |
| A person changes the room before any AirPlay shows | `woke` ends: nothing at the end (roomsim) |
| The end missed (no answer), then an app opened | no media event lately: cleared, the box stays on (roomsim) |
| An app opened less than a check before a cast | one answer covers both: the cast counts as the one that woke the box (roomsim's `ap_open_then_cast`, accepted) |

## 5. Settings, events, documentation

- Property **Sleep After AirPlay (s)**, RANGED_INTEGER 0–300, default 20;
  0 turns the rule off. Room Automation must be On.
- No new event or variable: "Put Apple TV To Sleep" and the sleep rule's
  events cover it.
- Last Action lines: "AirPlay session on the Apple TV it woke: it sleeps
  20 s after the session ends", "AirPlay ended: the Apple TV sleeps in
  20 s unless something starts on it", "Kept on: something was opened on
  the Apple TV after AirPlay ended", "Kept on: a new AirPlay session
  started".

## 6. Control4 guidelines

Control4's own AV devices have no counterpart to this rule; it is the same
kind of automation as the driver's sleep rule (S1), which follows
Control4's room model: the driver turns the room off with `ROOM_OFF`
through the existing rule and never switches sources itself. It is off when
Room Automation is Off (EC4 D1) and when the property is 0. The extra mDNS
question uses the same binding and window as discovery
(`atv/transport.lua`), local network only, one question per box event
burst while a session that woke the box is possible.

## 7. Implementation

- `atv/mdns.lua`: `parse(bytes, service)` reads instances of any service;
  `id` falls back to TXT `psi` and `flags` to TXT `flags` for AirPlay;
  `mdns.AIRPLAY_SERVICE`, `mdns.airplay_session(entry)`.
- `atv/transport.lua`: `mdns_query(handlers, ms, service)`.
- `atv/app.lua`: passes the box's events to the room
  (`room:on_box_event(name)`), runs the check the room asks for
  (`actions.check_airplay`) and returns its answer
  (`room:on_airplay(state)`); the property.
- `atv/room.lua`: the state of §3.
- `driver.xml`, `www/documentation.html`, `CHANGELOG.md`.
