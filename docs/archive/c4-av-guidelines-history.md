# c4-av-guidelines: history moved out of `c4-av-guidelines.md`

Moved from [`c4-av-guidelines.md`](../c4-av-guidelines.md) on 2026-12-08 to keep that contract under 40 KB; current decisions stay there. Nothing here is a current rule.

## 4. Where the documentation is silent or contradicts itself

### 4.1 Silent

1. **Room commands for a driver.** The API reference documents no command
   that selects a room's source or turns a room off; `SELECT_VIDEO_DEVICE`
   and `ROOM_OFF` appear only in Snap One's sample and library code (G9).
2. **Which rooms a device is a source in.** No documented call lists them
   (G16).
3. **What Director sends a source's proxy** at a selection, a second
   selection and Room Off, and in which order relative to variable 1000
   changing (G13, G14; EC4 §1.3, §2.2).
4. **Room variables beyond 1000 and 1019.** The API lists the room's
   variables by position; only Snap One's library names the ids (G8, G15;
   EC4 §1.2).
5. **A driver in the volume path while another source plays.** No page says
   how a volume device that is not the room's audio device passes volume on
   (G23).
6. **Logging properties.** No standard name or behaviour for a debug switch
   in Composer (G35; AWOL §4.1 item 9).
7. **Capability changes on an installed device.** The docs do not say a
   controller reboot is needed; the owner's other projects found that it is
   ([`composer-remote.md`](../composer-remote.md), rule 10).
8. **Timing.** No page gives a deadline for a notification or says Director
   retries one (G3; AWOL §4.1 item 1).

### 4.2 Contradictions

1. **Room variable 1030** is `MEDIA_SCENE_ACTIVE` in Snap One's library and
   "Linked" in the API's list (EC4 §1.2): which is right on 3.4.3 is K1's
   question (G15).
2. **Log levels:** the Fundamentals' example and the API's `DebugLog`
   example order the levels differently (G35; AWOL §4.2 item 7).
3. **`OnDriverDestroyed`:** the API page says Director kills the driver's
   timers; the Fundamentals' samples cancel them themselves (G55; AWOL §4.2
   item 9). The driver cancels its own.
4. **When `sort_order` arrived** for conditionals, events and actions
   differs between pages (G39, G44; AWOL §4.2 item 8).
5. **Password properties:** a STRING with a password flag in the
   Fundamentals, a "String Password" type in the XML type table (G37; AWOL
   §4.2 item 16). The driver keeps secrets out of properties either way.
6. **The volume slider rate** is documented only in the best practices, not
   on the receiver capability pages (G21).

## 8. What was not carried over from the display checklist

The AWOL checklist's rows that serve a display, and why none of them is a
row here (its ids, for reference):

| AWOL rows | Topic | Why not here |
|---|---|---|
| A3 to A5, A19, A21, A91, A92 | A display's `ON` and `OFF`, warm-up, power notifications | The Apple TV's power proxy is the stock driver's (G14); the companion shows the box's real power on its own surfaces. |
| A6, A7, A14 to A16, A25, A36 to A38 | Inputs, `SET_INPUT`, `INPUT_CHANGED`, audio and video connections of a display | The companion has no inputs and is not in the video path. |
| A10, A11, A33 | Navigation keys and Navigator transports | The stock driver keeps navigation and the Navigator's Apple TV screen (design.md §1). |
| A17, A30 | Channels, tuner, tone | No such controls. |
| A26, A31 | `has_audio` and the connection counts of a display | Not a display; the counts of whatever proxy G1 picks follow its connections (G25). |
| A42 | An IR binding | No IR for anything the network can do (OWNER). |
| A43, A44 | Universal minidriver inputs, on-screen binding | The stock driver's concern, if anyone's. |
| A59, A76, A77 | A typed address, Wake-on-LAN, following a static address | The box is found by its mDNS identity and woken by a Companion command (G58). |
| A66 | Light-source hours and projector faults | A projector's. |
