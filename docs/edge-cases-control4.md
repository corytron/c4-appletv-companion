# Control4-side edge cases: the Apple TV companion driver

> **Research for the room-logic contract (#2), 2026-12-04. Read-only desk
> research:** nothing on the controller, in Composer or on the Apple TV was
> touched, and no command was sent to any device. This note covers what
> Director, Composer and the rooms do around the companion driver: what it can
> read about a room, what it can send to one, and a rule for every corner
> case. The Apple TV side (wake, sleep, screensaver, pairing, the Companion
> connection and whether it survives sleep) is a sibling note written in
> parallel; where a rule here depends on it, the case says so. Every rule is a
> proposal; the contract ([`design.md`](design.md)) decides.

The owner's rule: before anything acts on its own, every lifecycle corner case
gets a decision. **A** = automatic (the driver does it by itself). **O** =
offered (one click: a property the dealer sets, an action, or a step the
Windows session does with the owner's standing approval). **F** = forbidden
without a click (some rows: never). A loop between the stock driver and ours
is a bug, and automation that makes a later manual fix harder is wrong.

## Sources and markers

- **[V]** verified at the cited source. **[I]** inferred, undocumented, or
  community evidence only. A claim can be [V] for "Snap One's own code does
  this" while the API reference says nothing; the source kind says which.
- Source kinds:
  - `API x/_y`, `FUND x/_y`, `XML x/_y`, `PP x/_y`: Snap One's DriverWorks
    references under `~/c4-tools/reference/`, in this order
    `docs-driverworks-api/source/includes/`,
    `docs-driverworks-fundamentals/source/includes/`,
    `docs-driverworks-xml/source/includes/`,
    `docs-driverworks-proxyprotocol/source/includes/`. Paraphrased, never
    quoted; only interface names appear as written.
  - `LIB file`: Snap One's helper library `~/c4-tools/drivers-common-public/`,
    read for practice only, never vendored.
  - `SAMPLE`: Snap One's public `snap-one/docs-driverworks` repository,
    `universal_minidrivers/um_driver2.lua` (commit `e1fefde`, 2020-07-28),
    read with `gh api`: Snap One's own sample code for the universal
    minidriver switcher that FUND `21_universal_minidrivers/_1-OVERVIEW.md`
    describes. Not part of the API reference.
  - `HOUSE-HUE`: measured on this house's controller (OS 3.4.2, later 3.4.3)
    by the Hue project: `~/projects/c4-hue-driver/docs/design.md` "Project
    APIs: verified on hardware", and the probe comments P9 to P12 on issue
    #557 of `corytron/c4-hue-driver` (2026-11-17).
  - `PRECEDENT`: the owner's other projects,
    `~/projects/c4-hue-driver/docs/syncbox-wirings-research.md` (a driver that
    follows a room through its variables) and
    `~/projects/c4-awolvision-driver/docs/edge-cases-control4.md` and
    `c4-av-guidelines.md` there (AV guidance, row A18).
  - `C4DOC`: Control4's public dealer documentation (docs.control4.com).
  - `COMMUNITY`: forum threads seen only as search summaries (c4forums refuses
    automated reads), the pyControl4 library, other people's drivers on
    GitHub. Weak evidence; never the only basis for an automatic action.

Placeholders, as everywhere in this repository: **9001** the stock Apple TV
driver (protocol device), **9002** its `media_player` proxy, **9100** the room.
Invented for this note: **9101** a second room, **9301** another source's proxy
(the Xbox), **9401** our companion device, **9402** a second companion device.

## Short answers

1. **Reading a room is documented.** `C4:RegisterVariableListener(room, var)`
   and `OnWatchedVariableChanged` follow a room's variables; the room's
   selected device is variable 1000. `C4:RoomGetId()` names only the room our
   own device sits in, and not during `OnDriverInit`. **No documented API
   lists the rooms in which a device is a source**, so the dealer picks the
   rooms, which is also what Control4's guidance asks for.
2. **Acting on a room is not documented in the API reference.** The only
   documented room commands are `CONTROL4` and `EXIT_NAVIGATION`.
   `SELECT_VIDEO_DEVICE {deviceid = <proxy id>}` is in Snap One's own
   minidriver sample, and `ROOM_OFF` in Snap One's own helper library; neither
   has been sent on this house. The documented alternative is events and
   variables that dealer programming acts on with Composer's own room
   commands.
3. **The guideline to mirror** is Control4's own: drivers should not select
   sources by themselves; when one does, the dealer picks the room in the
   driver's properties and can switch it off (PP 116/_1). Control4's own
   minidriver switcher changes a room's source only in rooms already on a
   related source, behind a property; Snap One's media library sends
   `ROOM_OFF` only to rooms still on its service. So: **opt-in per room;
   turn a room on only when it is off (switching from another source is a
   separate opt-in); turn a room off only where the Apple TV is still its
   source.**
4. **The two biggest risks are the stock driver's Menu taps and a box left
   awake.** The Menu tap that the stock driver sends when a room selects the
   Apple TV wakes the box, which would look like a person's wake (C3), and
   interrupts playback (C5); a Menu command at Room Off can wake a box we
   just put to sleep (C4). And a box that stays awake after a Control4 Room
   Off makes no wake signal the next time someone picks up the Siri Remote,
   so the main feature works once and then never again (C1).

## 1. Reading a room

### 1.1 The APIs

| API | What it gives | Since | Mark and source |
| --- | --- | --- | --- |
| `C4:RegisterVariableListener(idDevice, idVariable)` | Changes of another device's variable arrive in `OnWatchedVariableChanged(idDevice, idVariable, strValue)`; the callback also runs once right after the listener is set; the call fails if the variable does not exist | 1.6.0 | [V] API `36_variable/_10-RegisterVariableListener.md`, `_9-OnWatchedVariableChanged.md` |
| `C4:UnregisterVariableListener`, `C4:UnregisterAllVariableListeners()` | Stop one, or all | 1.6.0; "all" is 3.3.0 on its page, 3.2.1 and 3.2.2 in the what's-new pages | [V] API `36_variable/_11`, `_10.5`; API `3_whats_new/_15`, `_16` |
| `C4:GetDeviceVariable(id, var)` | One value as a string, nil if not found; not in `OnDriverInit` | 1.6.0 | [V] API `36_variable/_5-GetDeviceVariable.md` |
| `C4:GetDeviceVariables(id)` | Every variable of a device with its details (proxy or protocol id); not in `OnDriverInit` | 2.8.0 | [V] API `22_miscellaneous/_12-GetDeviceVariables.md`; table shape [V] LIB `global/handlers.lua` |
| `C4:RoomGetId()` | The room that contains **this** driver; not in `OnDriverInit` | 1.6.0 | [V] API `22_miscellaneous/_33-RoomGetID.md`; safe-usage table marks it unsafe in init, API `22_miscellaneous/_25.2-SafeUsageTable.md`, FUND `28_api_specific_info/_2-DRIVERINIT.md` |
| `C4:GetRoomID(proxyId)` | The room another device is **located** in | **4.1.0** (not on the house's 3.4.x) | [V] API `9_helper/_9.5-getroomid.md`, `3_whats_new/_6-WhatsNewin410.md` |
| `C4:GetDevices{DeviceIds = "..."}` | Name, driver file, `roomId` and `roomName` (the location), and a `proxies` or `protocol` sub-table | 2.10.0 | [V] API `22_miscellaneous/_9-GetDevices.md`; filters must be strings [V] HOUSE-HUE |
| `C4:GetDevicesByC4iName("roomdevice.c4i")` | `{ [roomId] = name }` for every room | undocumented | [V] HOUSE-HUE (OS 3.4.2); [V] LIB `global/lib.lua`, `global/msp.lua` and SAMPLE use it to list rooms |
| `C4:RegisterSystemEvent(id, 0)` + `OnSystemEvent(data)` | Project events: `OnPIP`, device online and offline; `OnItemAdded`, `OnItemRemoved`, `OnItemNameChanged` by name. **None reports a room's power or selection** | — | [V] API `7_event/_1-RegisteringforSystemEvents.md`, `_5.5-RegisterSystemEvent.md`; ids 7, 8, 11, 12 (`OnItemMoved`) [V] LIB `global/handlers.lua`; `OnItemMoved` never seen on the house [V] PRECEDENT Hue `scene-rooms-research.md` E11 |

### 1.2 The room's variables

The API lists the room's variables in order from `VARIABLE_ID_START`, and its
example watches 1000 (selected device) and 1019 (in navigation), which fits
"1000 plus the position" [V for 1000 and 1019: API
`36_variable/_12-ListofRoomVariables.md`]. Snap One's library names the same
ids [V: LIB `global/lib.lua` `ROOM_VARS`], so the others are [V] as Snap One's
own reading and [I] as far as the reference goes. Control4's dealer help shows
the same names as programming events [V: C4DOC "Example: Using room
variables"]. The ones this driver uses:

| Id | Name | Use here | Value |
| --- | --- | --- | --- |
| 1000 | `CURRENT_SELECTED_DEVICE` | Is the room off, on the Apple TV, or on another source | A device id as text; the API's sample output shows a plain number [V]. Snap One's code reads a non-number as 0 [V: LIB `global/msp.lua` `OWVC.ParseRoomIdSource`]. **It holds the proxy id** (9002, not 9001): Snap One's sample compares it with a proxy id [V: SAMPLE]; a community Companion driver says the same [COMMUNITY: `bmrowe/control4-apple-tv`]. "0 at Room Off": the Hue sync box driver derives "room off" from this value and followed Room Off on the house [V: HOUSE-HUE #557 P11; PRECEDENT `src/hue_syncbox/syncbox/room.lua`], but no log line of the raw value was posted [I] |
| 1001 | `CURRENT_AUDIO_DEVICE` | A Listen selection | [I] a device id |
| 1002 | `CURRENT_VIDEO_DEVICE` | A Watch selection | [I] a device id, 0 for none |
| 1008 | `CURRENT_VIDEO_PATH` | Not needed in v1 (diagnostics only) | [I] text with one `<id>` per device, like 1007 [V: LIB `global/msp.lua` `OWVC.ParseRoomIdRoute` for 1007] |
| 1010 | `POWER_STATE` | Shown, never decisive | Format undocumented [I]; pyControl4 reads it as a number, non-zero meaning on [COMMUNITY] |
| 1024, 1026, 1027 | `LINKED_ROOM_LIST`, `ROOMOFF_IS_LINKED`, `SELECTIONS_LINKED` | Linked rooms (case R6) | [I] format |
| 1029 | `ROOM_HIDDEN` | Shown only | [I] |
| 1030 | `MEDIA_SCENE_ACTIVE` (library) / `Linked` (API list) | A media scene is running (case R7) | The two sources name this id differently [V both]; [I] which is right on 3.4.3 |

**Recommendation (PRECEDENT Hue `room.lua`):** at late init, read
`GetDeviceVariables(room)` and take the ids by name when it answers; use the
numbers above only as the fallback, and treat 1000 as the only decisive one.

### 1.3 Listener semantics, and what follows

- **The first callback is a reading, not a change.** It comes right after
  registering [V: API 36/_10]; whether inside the call or a moment later is
  not documented [I]. Every first value after a register, a start or an
  update is a **baseline**: it never triggers an action.
- **Register at late init, inside `pcall`.** `RegisterVariableListener` fails
  for a missing variable [V: API 36/_10; FUND 28/_2]; a listener on a room id
  that does not exist raised no error on the house [V: HOUSE-HUE #557 P12],
  so silence is also possible and is handled as "cannot follow" (case L9).
- **Unregister before registering**, as the API's example and Snap One's
  library do [V: API 36/_10; LIB `global/handlers.lua`
  `RegisterVariableListener`], and `UnregisterAllVariableListeners` in
  `OnDriverDestroyed` and before re-registering after an update.
- **Changes come in bursts.** For a device on the path, Director sent each
  burst of a selection twice, 10 to 18 ms apart [V: HOUSE-HUE #557 P9]; the
  room's own variables are set one at a time. A 1 s settle before deciding
  (PRECEDENT Hue `room.SETTLE_MS`) folds them.
- **Watch every room's 1000, not only the chosen ones.** Snap One's own code
  registers 1000 on every room [V: LIB `global/msp.lua` `RegisterRooms`;
  SAMPLE `RegisterRooms`]. This driver needs it to know whether **any** room
  is on the Apple TV (cases C1, C3, R5); a listener per room is cheap.
- Values come from another driver: parse them as untrusted text (bounded
  length, whole numbers only), as the Hue room module does.

### 1.4 Which rooms is the Apple TV a source in?

The Apple TV can be a Watch (and Listen) source in several rooms: a room lists
a source when Director finds a path from it to the room's endpoints [V:
C4DOC `room_connection_types.htm`; FUND `11_connections/_4-NONBINDINGCONNECTION.md`
describes a source appearing in a room through such a path]. Nothing tells a
driver which rooms those are:

| Way | What it gives | Verdict |
| --- | --- | --- |
| `GetDevices` `roomId`, `GetRoomID(proxy)` | The room the device is **located** in, which is where Composer filed it, not where it plays [V: API 22/_9; API 9/_9.5, 4.1.0 only] | Not the answer |
| `C4:SendToDevice(room, "GET_LISTEN_DEVICES", {})` | Snap One's library uses its **return value** as the room's Listen source list [V: LIB `global/msp.lua` `GetQueueIDByRoomID`], while the API page says `SendToDevice` returns nothing [V: API `32_serial_network_device/_19-SendToDevice.md`]. A `GET_WATCH_DEVICES` twin is a guess by analogy | [I] until K4; a diagnostic at most ("the Apple TV is not a Watch source in that room") |
| Director's REST list `/locations/rooms/{id}/video_devices` | Devices located in the room, not every playable one; reportedly broken on OS 3.2.3; not reachable from Lua anyway [COMMUNITY: pyControl4 `room.py` docstrings] | No |
| `C4:GetProjectItems()` XML | Whether a room's items carry its source lists is undocumented [V: API `22_miscellaneous/_17-GetProjectItems.md` gives no schema] | [I]; K4 may dump it once |
| Walking bindings (`GetBoundConsumerDevices` from the Apple TV's HDMI out onward) | Candidates along cables; a room's endpoint bindings are not readable through any documented call | No |
| Learning: rooms whose 1000 has been 9002 | True, passive, safe | Useful for the read-only `Rooms` row; never to enable a room |
| **The dealer picks the rooms** in a property | Exactly what Control4's guidance recommends: a dealer setup on the properties page naming the room [V: PP `116_proxy_and_protocol_best_practices/_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md`] | **The way** |

For the picker: a `DEVICE_SELECTOR` property takes driver file names of
proxies or protocols as items, may be multi-select, and reads in Lua as a
comma-separated list of device ids [V: FUND
`15_composerpro_interface_into_the_sdk/_3.1-DEVICESELECTOR.md`; XML
`20_properties/_55-multiselect.md`]. `roomdevice.c4i` as an item is shown for a
`DEVICE_SELECTOR` **command parameter** in Snap One's Jumpstart [V: FUND
`26.5_jumpstart/_2.5-DriverDesignation.md`]; as a **property** item it is [I]
(K5). The same page says that pressing Set "binds" the driver to the chosen
devices [V]; what that binding is and what it leaves behind when a room is
deleted is [I] (K5). Fallback if K5 fails: up to four `DYNAMIC_LIST` rows,
each listing the rooms by name plus "None", filled from `roomdevice.c4i` [V:
FUND `15_composerpro_interface_into_the_sdk/_2-DYNAMICLISTPROPERTIES.md`;
PRECEDENT Hue Follow Room].

### 1.5 The Apple TV's own ids

- The dealer picks the stock device in an `Apple TV` `DEVICE_SELECTOR` whose
  item is the stock driver's file name (`appleTV.c4z` per the handoff; the
  exact spelling and case Composer accepts is K5). Snap One's own Jumpstart
  example even lists an Apple TV file as a selector item [V: FUND 26.5/_2.5].
- From the protocol id, `GetDevices{DeviceIds = "9001"}` gives the
  `proxies` table, hence 9002 [V: API 22/_9 example 3; HOUSE-HUE shape].
  `GetBoundConsumerDevices(9001, 5001)` found a proxy the same way on the
  house for the Hue drivers [V: HOUSE-HUE]; for the stock driver [I].
- When the property is empty and exactly one stock device exists
  (`GetDevicesByC4iName` on the stock file name), the driver may **use** it for
  reading and say so in Status; it never writes the property, and with two or
  more it waits for the dealer.
- The proxy itself has a `POWER_STATE` variable (Control4's own idea of power,
  seen in the read-only look of 2026-12-04 [V: handoff]). Proxy `ON` and `OFF`
  only change the power Composer and Navigator show [V for the DVD proxy:
  PP `16_dvd_player_proxy_commands/_28-ON.md`; the `media_player` proxy is not
  in the local proxy guide, so [I] that it behaves the same]. If K7 shows it
  flips at every Control4 `ON` and `OFF`, it is a second, cheaper signal that
  **Control4** just turned the Apple TV on (case C3).

## 2. Acting on a room

### 2.1 What exists

| Way | Status | Notes |
| --- | --- | --- |
| `C4:SendToDevice(room, "CONTROL4", {})`, `"EXIT_NAVIGATION"` | [V] documented: API `22_miscellaneous/_6-Exit_Navigation.md`, `36_variable/_12` | Navigation mode only; not a source |
| `C4:RoomSelectNav(room)` | [V] documented: API `22_miscellaneous/_34-RoomSelectNav.md` | Forces on-screen navigation; not a source |
| Any unknown command to a room | [V] API `19_media_management_miscellaneous/_2-Room_Keypress_Commands_from_Receiver_Driver.md`: commands the room does not know are passed to the selected device | So a misspelled room command is not an error: it lands on whatever the room is playing. Spell exactly; verify the effect |
| `C4:SendToDevice(room, "SELECT_VIDEO_DEVICE", {deviceid = 9002})` | [V] SAMPLE: Snap One's minidriver switcher sends exactly this, with the proxy id, to rooms whose selected device is the minidriver proxy, from a 500 ms timer. [COMMUNITY] pyControl4 sends the same command and key (lower-case `deviceid`, an integer) through Director's REST API; a community Companion driver sends both `deviceid` and `DEVICE_ID` and checks 1000 afterwards, which suggests the key is not obvious and the variable lags. **Not in the API reference; never sent on this house** | K2 |
| `C4:SendToDevice(room, "SELECT_AUDIO_DEVICE", {deviceid = ...})` | [COMMUNITY] pyControl4 only | Not used: a wake means picture |
| `C4:SendToDevice(room, "ROOM_OFF", {})` | [V] LIB `global/msp.lua` (sent to every room whose current digital-media service is this one, at log-out); [COMMUNITY] pyControl4. **Not in the API reference; never sent on this house** | K3 |
| `C4:SendToDevice(room, "SET_DEVICE_HIDDEN_STATE", ...)`, `"GET_LISTEN_DEVICES"` | [V] LIB `global/lib.lua`, `global/msp.lua` | Shows Snap One drives rooms by `SendToDevice`; not used here |
| `C4:SendToProxy(binding, ...)` | [V] API `25_proxy/_6-SendToProxy.md`: it addresses a proxy bound to one of **our** bindings | Not a way to reach a room |
| A room command named `ROOM_ON` | Not found in any source read | Selecting a device is what turns a room on |
| **Dealer programming** on our events, using Composer's room commands | The room's variables are documented as programming events and conditions [V: C4DOC "Example: Using room variables"]; that Composer's Room object offers "select a video device" and "Room Off" as commands is [I] here (the Windows session reads the exact labels, K11) | The documented route, and the one to recommend to a dealer who wants control |

### 2.2 What a selection sets off

A selection sent by the driver runs Director's pathing exactly like a person's
pick [I, by the commands' nature; SAMPLE relies on it]: the receiver and TV
come on and switch inputs, and the Apple TV's proxy gets `ON` (a community
Companion driver handles that `ON` and the Room Off `OFF` [COMMUNITY:
`bmrowe/control4-apple-tv`]). The stock driver's **Send Menu Tap on ON** then
sends a Menu tap to the box [V: the property exists, handoff; I: when it
fires]. Other drivers that follow the room (for example the owner's Hue sync
box driver) react as to any pick. Navigators show the room on the Apple TV.

### 2.3 Confirmation and idempotence

- `SendToDevice` returns nothing and confirms nothing [V: API 32/_19]; to a
  device that does not exist it is silent [V: HOUSE-HUE].
- So every room command is **verified** by watching 1000: 9002 within 5 s
  after a select, 0 within 5 s after a Room Off [I: 5 s; K2 and K3 time it].
  A command that does not land is reported (Status, Last Action, the
  `Automation Skipped` event) and counts towards the flap cap (F2).
- **Re-read 1000 with `GetDeviceVariable` just before sending.** If the room
  already holds the target state, or changed since the decision, nothing is
  sent. A repeated selection of the Apple TV is not harmless: it sends `ON`
  again, and with it the Menu tap (C5).

### 2.4 Control4's guidance and its own sources: the guideline to mirror

| Source | What Control4 does or says | What it means here |
| --- | --- | --- |
| PP `116_proxy_and_protocol_best_practices/_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md` [V] | Source selection belongs to Control4's UI; rooms ignore unsolicited AV notifications and never run pathing backwards; drivers are discouraged from selecting sources themselves; a driver that does should let the dealer set it up in properties, naming the room, and the behaviour must be selectable, not forced | Every room action is opt-in, per room, off by default; programming hooks are always there |
| FUND `21_universal_minidrivers/_1-OVERVIEW.md` [V] and SAMPLE | Control4's own minidriver switcher "takes over" as the room's selected device, only in rooms already on the minidriver, toggled by a property in the device driver | Control4 itself changes a room's source from a driver, in a narrow, property-gated case |
| LIB `global/msp.lua` [V] | Snap One's media-service library sends `ROOM_OFF` only to rooms whose current service is its own | Room off at sleep only where the Apple TV is still the source |
| Sonos and Bluesound drivers [COMMUNITY: Roon forum, 2019; c4forums summaries] | Two separate options, "Auto Power Rooms" (rooms that are off) and "Override Rooms" (rooms on another source) | Turning an off room on and taking a busy room over are two decisions, the second off by default |
| PRECEDENT AWOL A18 and R11 | The projector driver never drives rooms; "room follows the device" is a later, opt-in, dealer-chosen setting | This driver is that setting, so it carries the same opt-in |

**Departure, written down:** reading the room to decide what the **box** does
(waking it when a room selects it, C2; putting it to sleep when no room uses
it, C1) is not pathing and moves no room. It is still opt-in.

## 3. Corner cases

Constants proposed (not properties unless section 4 says so):
`ROOM_SETTLE` 1 s, `WAKE_HOLD` 1 s (the Awake state must hold this long before
a room is switched on), `C4_WAKE_WINDOW` 20 s, `ROOM_OFF_QUIET` 20 s,
`VETO_WINDOW` 60 s, `VERIFY` 5 s, flap cap 6 automatic room actions per room
per 2 min then a 10 min pause (owner, #52; was 4 per 10 min then 30 min), reconnect gap `G` 10 min. Every number is for
the 2026-12-05 timings to correct.

### 3.1 The room's state at a wake or a sleep

| # | Case | What happens on the Control4 side | Rule |
| --- | --- | --- | --- |
| R1 | The box wakes; a room in `Rooms On At Wake` is off (1000 = 0) | Nothing by itself: Control4 never learns of a wake [V: PP 116/_1] | **A**: after `WAKE_HOLD`, if the wake is not Control4's (C3) and no room is already on 9002 (R5), re-read 1000; still 0, not linked (R6), not latched (C7), under the cap (F2): `SELECT_VIDEO_DEVICE {deviceid = 9002}`; verify; Last Action; event `Room Turned On`. Rooms not listed: only the `Woke` event |
| R2 | The box wakes; the room is on another source (1000 = 9301, the Xbox) | — | **O**: nothing by default; event `Woke` with `WAKE_CAUSE` and the room's state for programming. `Switch From Another Source` = Yes makes it **A** (owner Q8). Reasons: the Siri Remote can wake the box by accident (picked up, a button brushed; which buttons wake it is the Apple-side note's), and taking a game away is worse than one tap on a Navigator; Control4's own pattern keeps the two options apart (2.4). **F** even with Yes: a room with a media scene running (R7) |
| R3 | The box wakes; the room is already on the Apple TV (1000 = 9002) | — | **A**: nothing. Never re-select (2.3, C5) |
| R4 | The Apple TV is a source in several rooms, several of them listed and off, and the box wakes | The Siri Remote carries no room. Selecting in two rooms runs two paths | **A** for exactly the rooms listed; Status warns when more than one room is listed ("a wake turns on 2 rooms"). **F**: guessing a room (the device's location, the last room that used it). Owner Q14: allow several, or one only |
| R5 | Another room (9101) is already on 9002 when the box wakes (the box had gone to sleep under it) | — | **A**: no room is switched on: the wake most likely belongs to the room already on the Apple TV. Event `Woke` only |
| R6 | The listed room has linked selections or a linked Room Off (1027, 1026; partners in 1024) | Linking is Director's: our select in 9100 also selects in its partners, our `ROOM_OFF` turns them off [I: behaviour by the variables' names; C4DOC lists them as programming items] | **F** automatic actions on a linked room; Status says why; the dealer unlinks or uses programming. The value format of 1026 and 1027 is K1 |
| R7 | A media scene is active in the room (1030, if K1 confirms the name) | Selecting another source breaks the scene [I] | **F** even with `Switch From Another Source` = Yes |
| R8 | The Apple TV is on the room's Listen list and picked under Listen (1000 = 9002, 1002 not 9002) | How Listen shows in the variables is [I] (PRECEDENT Hue research 2.2; K1) | **A**: counts as "on the Apple TV" for every rule (no select at wake, room off at sleep) |
| R9 | The room or the Apple TV is hidden in the room's Navigator list | Whether a hidden source can still be selected by command is [I] | **A**: verification (2.3) catches a select that does not land; Status says so |

### 3.2 The sleep side

| # | Case | Rule |
| --- | --- | --- |
| S1 | The box sleeps; a room in `Rooms Off At Sleep` is on 9002 | **A**: after `Room Off Delay (s)` (default 10), if the box is still asleep and 1000 is still 9002: `ROOM_OFF`; verify 1000 = 0; event `Room Turned Off`. Owner Q9: the delay's default |
| S2 | The box sleeps; the room is on another source | **A**: nothing. **F**: `ROOM_OFF` (Snap One's own rule, 2.4) |
| S3 | The box sleeps and wakes again inside the delay (a person changed their mind) | **A**: the pending room off is cancelled; nothing is selected (the room is still on the Apple TV) |
| S4 | The box sleeps by its own Sleep After timer | **A**: as S1. Control4's own set-up guide tells installers to set Sleep After to Never [V: C4DOC Apple TV driver quick-start, 2021], so with Never this case does not happen; allowing auto-sleep is the owner's Q7, and then the room goes off with the box, by design |
| S5 | The box wakes and sleeps again before `WAKE_HOLD` or before the select was sent | **A**: the pending select is cancelled |
| S6 | Several listed rooms are on 9002 when the box sleeps | **A**: `ROOM_OFF` to each listed room that is still on 9002; unlisted rooms are left on (their Navigators show an Apple TV with a dark picture, as today) |
| S7 | The box goes to sleep while the Companion connection is down | **A**: nothing (the state is unknown); the reconnect reading is a baseline (L4) |

### 3.3 When Control4 starts it

| # | Case | What happens | Rule |
| --- | --- | --- | --- |
| C1 | **Control4 Room Off** (1000 goes 9002 → 0) while the box is awake | Director sends `OFF` to 9002, which only changes the power shown [V for the DVD proxy, PP 16/_27-OFF; I for `media_player`]; the box stays awake. With Sleep After = Never it then never sleeps, so the next Siri Remote press makes **no wake signal** and R1 never fires again until something puts it to sleep | **A** when `Sleep At Room Off` = On (owner Q10; recommended On): after a short delay (10 s, so the stock driver's own Menu command lands first, C4), if **no room** has 1000 = 9002 and the box is awake: HID Sleep; event `Put To Sleep`. **F**: sleeping the box while any room is still on 9002 (the box is shared, R5); at a start or update (L2, L3). Loop check: our Sleep makes an Asleep reading; S1 finds no room on 9002; nothing more. Owner Q10b: does a room leaving the Apple TV for another source (not a Room Off) count too? |
| C2 | Control4 selects the Apple TV in a room (1000 → 9002) while the box is asleep | Today the stock driver's Menu tap on `ON` is what wakes it [I: K6a] | **A** when `Wake On Room Select` = On (owner Q13): HID Wake, marked as Control4's wake. It follows Control4's own selection, which the guidance allows. With it, the dealer can turn the stock Menu taps off (O, below) |
| C3 | The stock Menu tap (or our own Wake of C2) wakes the box after Control4 selected the Apple TV in **another** room (9101) | Our wake rule would switch on 9100 (listed, off): **wrong** | **A** guard: a wake within `C4_WAKE_WINDOW` after any room's 1000 became 9002, after our own Wake command, or after the proxy's `POWER_STATE` went on (if K7 shows it does), is **Control4's**: `WAKE_CAUSE` = CONTROL4, no room action. **F**: acting on it. This is why every room's 1000 is watched (1.3) |
| C4 | **Send Menu Tap/Hold on OFF**: at Room Off the stock driver sends Menu to the box; if it arrives after our Sleep (C1) it may wake the box, R1 switches the room back on: **a loop** | Community reports Room Off sending Menu commands [COMMUNITY: c4forums topic 33135, summary]; the stock route runs through HomeKit, timing unknown [I: K6b] | **A** guards: no room is switched on by a wake within `ROOM_OFF_QUIET` after a Control4 Room Off of a room that was on 9002, or after our own Sleep; and the C1 delay. **O** (owner Q13): the Windows session sets the stock `Send Menu Tap/Hold on OFF` to off (it is a Composer property change, covered by standing approval once the owner chooses) |
| C5 | Our select (or any second selection) sends `ON` again, the stock driver sends a Menu tap to a box that is **already awake and in use** | Menu is "back": playback that a person started a second ago exits. Selecting the Apple TV in a second room interrupts the first room's playback the same way, and turning `Send Menu Tap on ON` off is the known fix [COMMUNITY: c4forums topic 31892, 2019, summary] | **A**: select as early as the guards allow (`WAKE_HOLD` 1 s) and never repeat (2.3). **O** (owner Q13): turn `Send Menu Tap on ON` off once C2 wakes the box on selection, which also fixes the second-room interruption |
| C6 | Programming already does the same thing (a dealer line on our `Woke` event and the property both on; or older lines on the room) | Two selects: the second repeats `ON` and the Menu tap (C5) | **A**: the re-read of 2.3 skips a room already on 9002. **O**: the manual says "the property or programming, not both". **F**: the driver reading, editing or disabling programming (`GetCodeItems` can read it from 3.3.0 [V: PRECEDENT AWOL F26], nothing writes it) |
| C7 | A person turns the room off (or picks another source) within seconds of our automatic select | The person wins | **A**: that room is latched "declined" until the box sleeps and wakes again; a select still pending is cancelled by the re-read; with C1 on, the box is put to sleep. **F**: switching that room on again from the same wake (flaps included) |
| C8 | A goodnight scene or schedule turns every room off | as C1 | **A** as C1 |
| C9 | Remote access (the app away from home) selects or turns off | ASSUMED identical to a local pick [I] | as C1 to C3 |
| C10 | Halo voice (the stock HomeKit route) wakes the box | [I] it can only be pressed while the Apple TV is the room's source | **A**: R3 (nothing), or C3's guard if a room just selected it |

### 3.4 Lifecycle

| # | Case | What Director does | Rule |
| --- | --- | --- | --- |
| L1 | First add | `OnDriverInit` then `OnDriverLateInit` with `DIT_ADDING` [V: FUND `28_api_specific_info/_3-DRIVERINIANDDESTRUCT.md`]; properties empty at first init [V: PRECEDENT AWOL F28] | **A**: watch and report; rooms empty and `Room Automation` Off, so no room command can be sent. **F**: any room or box command |
| L2 | Director restart, controller reboot (`DIT_STARTUP`) | All inits, then all late inits; bindings complete at late init [V: FUND 28/_3]; timers and listeners gone; properties and persisted values back [V: API `26.5_persistence/_4-PersistSetValue.md`] | **A**: at late init, register every room's listeners; their first values and the Companion's first state after connect are **baselines**; events fire only for a change against the last persisted state. **F**: any room or box command at start ("restore the room", "the box is awake, so turn the room on") |
| L3 | Update in place (`DIT_UPDATING`) | `OnDriverDestroyed`, then init and late init; all timers killed [V: API `22_miscellaneous/_24-OnDriverDestroyed.md`; FUND 28/_3]; properties, persisted values, variables' ids and programming kept [V: FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md`] | **A**: `UnregisterAllVariableListeners` in `OnDriverDestroyed`; a generation number makes stray callbacks return; a pending delayed room off or sleep is **dropped**, said in Last Action, not resumed (simplest; the owner may ask for the AWOL T3 resume instead) |
| L4 | The Companion connection drops and comes back | Control4 sees nothing | **A**: a state seen after a reconnect is a baseline **unless** the Apple-side note shows the box closes Companion when it sleeps; then an Asleep → (reconnect) → Awake sequence inside one running driver, with a gap under `G`, counts as a wake. **F** until that is measured: acting across a reconnect |
| L5 | The stock device is deleted | Its ids leave the project; programming and room sources naming it go; `OnItemRemoved` if registered [V: API 7/_1]; our selector may keep a stale id [I: K5] | **A**: checked at late init, on `OnItemRemoved`, and hourly with `GetDevices`; automation stops, Status names it. **F**: adopting another Apple TV by itself |
| L6 | The stock driver re-added (new 9001/9002), as Snap One's own fixes have sometimes required | New ids; the dealer must add it to the rooms again | **O**: the dealer picks it (or the action `Use The Apple TV Found` when exactly one exists); until then L5's stop. **F**: re-adopting by itself when one was picked before |
| L7 | The stock driver updated in place by Control4 | Ids kept [I for a driver we do not own]; its properties (the Menu taps) may get new defaults | **A**: nothing; **O**: K6 again after a stock update |
| L8 | A listed room renamed | Id kept [V: HOUSE-HUE #557 P12] | **A**: nothing; names refresh on `OnItemNameChanged` or the hourly read |
| L9 | A listed room deleted | Gone from `roomdevice.c4i`; a listener on it stays silent [V: HOUSE-HUE #557 P12] | **A**: dropped from the active set; Status names the gone id. **F**: substituting another room |
| L10 | The Apple TV removed from a listed room's sources | What `SELECT_VIDEO_DEVICE` does then is [I] (K2c) | **A**: verification fails, Status says so, the cap pauses the room |
| L11 | Our device moved to another room | `RoomGetId` follows [V: API 22/_33] | **A**: nothing depends on our own room |
| L12 | Our device deleted | `OnDriverRemovedFromProject`, then `OnDriverDestroyed` [V: API `22_miscellaneous/_26-OnDriverRemovedFromProject.md`, `_24`] | **A**: unregister and stop. **F**: a "last" room off or box sleep (deleting a device never switches anything) |
| L13 | Two companion devices on the same Apple TV (a re-add, a typo) | Both would act: double selects (C5) | **A**: each lists the devices of our file and their picked proxy; only the lowest device id acts, the other shows "duplicate of 9401" and does nothing. **F**: both acting |
| L14 | Project restored from a backup | Properties come back with the project; device and room ids [I] unchanged | **A**: validated at late init as L5 and L9 |
| L15 | OS 3.x to 4.x | Nothing documented changes room variables, listeners or `SendToDevice`; `GetRoomID` (4.1) is not needed; the room commands are undocumented on both [V: API `3_whats_new/`] | **A**: no OS gate; verification (2.3) catches a command a new OS ignores and pauses that room. **O**: K2 and K3 again after an OS upgrade |

### 3.5 The dealer, and flapping

| # | Case | Rule |
| --- | --- | --- |
| D1 | The dealer wants no room logic at all | **A**: `Room Automation` Off (the default) or no rooms listed: the driver only reports (rows, variables, events, conditionals) |
| D2 | The dealer wants to do it in programming | **O**: events, variables and conditionals of section 4; the recipe in the manual (4.6) |
| D3 | Temporary pause (a party, a technician) | **O**: commands `Pause Room Automation` (minutes) and `Resume Room Automation`; persisted with its end time |
| F1 | Wake and sleep flap (a link drop, a quick remote mash) | **A**: `WAKE_HOLD`, the S1 delay and the settle fold them |
| F2 | Automatic actions keep happening | **A**: at most 6 per room in 2 min; then the room pauses for 10 min (owner, 2026-12-08, #52: 4 in 10 min paused people toggling the remote; a real loop cycles every ~10 s and is still caught within a minute), Status and the `Automation Paused` event say so |
| F3 | Power unknown (not paired, not connected, no first push yet) | **A**: no actions; `POWER_STATE` "Unknown"; conditionals answer false |

## 4. What the driver exposes

Names, types, ids and list items of everything below are frozen at the first
release; events and commands are never removed, variables never removed,
renamed, retyped or reordered; properties may be added or removed but not
retyped [V: FUND 14/_2]. Variables are added in `OnDriverInit`, always in the
same order [V: FUND 28/_2]. v1 declares only what a dealer outside this house
would use.

### 4.1 Properties (writable)

| Property | Type | Default | Cases |
| --- | --- | --- | --- |
| `Apple TV` | `DEVICE_SELECTOR`, the stock driver's file, single | empty (1.5) | 1.5, L5, L6 |
| `Room Automation` | LIST Off / On | Off | D1 |
| `Rooms On At Wake` | `DEVICE_SELECTOR`, `roomdevice.c4i`, multi (fallback 1.4) | none | R1, R4 |
| `Switch From Another Source` | LIST No / Yes | No | R2 (owner Q8) |
| `Rooms Off At Sleep` | `DEVICE_SELECTOR`, `roomdevice.c4i`, multi | none | S1, S6 |
| `Room Off Delay (s)` | RANGED_INTEGER 0–300 | 10 | S1, S3 (owner Q9) |
| `Sleep At Room Off` | LIST Off / On | Off (house: On, owner Q10) | C1 |
| `Wake On Room Select` | LIST Off / On | Off (house: owner Q13) | C2 |
| `Debug Mode` | LIST Off / On | Off | house convention |

### 4.2 Properties (read-only)

`Driver Version` · `Status` · `Apple TV Power` (Asleep / Awake / Screensaver /
Unknown) · `Last Action` (one dated line: what, which room, why; or why not) ·
`Rooms` (each watched room's state: off, Apple TV, another source, linked,
paused) · `Attention` (what needs the dealer: a gone device or room, a
duplicate, a paused room, a stock Menu tap setting that fights C1).

### 4.3 Events

`Woke` · `Went To Sleep` · `Screensaver Started` and `Screensaver Ended` (only
if the Apple-side note shows the box reports them) · `Room Turned On` · `Room
Turned Off` · `Put To Sleep` · `Woken For Room` (C2) · `Automation Skipped`
(the reason in `LAST_SKIP_REASON`) · `Automation Paused` · `Connected` ·
`Disconnected`. Fired only for real changes, never for a baseline (L2).

### 4.4 Variables and conditionals

Variables: `AWAKE` (BOOL), `POWER_STATE` (STRING: ASLEEP, AWAKE, SCREENSAVER,
UNKNOWN), `WAKE_CAUSE` (STRING: OTHER, CONTROL4, UNKNOWN; "other" means not
attributed to Control4, never "remote", which the driver cannot know),
`LAST_ROOM_ID` (NUMBER, the room last switched by the driver),
`LAST_SKIP_REASON` (STRING), `CONNECTED` (BOOL).

Conditionals (answered in `TestCondition` [V: FUND
`10_conditionals/_4-USINGTHETESTCONDITIONFUNCTION.md`]): BOOL `Apple TV is
awake`; BOOL `Last wake came from Control4`; BOOL `Room automation is on`;
ROOM `Room last switched is` [V: the ROOM type, FUND
`10_conditionals/_9-XMLINAROOMTYPECONDITIONAL.md`]. Dynamic conditionals are
OS 4.1 only [V: PRECEDENT AWOL A64], so the set is static.

### 4.5 Commands (programming) and actions

Commands: `Wake`, `Sleep` (the box, HID 13 and 12, per the Apple-side note),
`Pause Room Automation` (RANGED_INTEGER minutes 1–240), `Resume Room
Automation`. **No** "select in room" command: Composer's own room commands do
that, and a second way would only invite C6.

Actions (Composer's Actions tab): `Use The Apple TV Found` (L6), `Refresh`
(re-reads rooms and devices, re-registers listeners).

### 4.6 The programming route (what the manual tells a dealer)

With `Room Automation` Off, the same behaviour in programming:

- When the companion fires `Woke`: if `Last wake came from Control4` is
  false and the room's `CURRENT_SELECTED_DEVICE` room variable is 0, select
  the Apple TV in that room.
- When it fires `Went To Sleep`: delay 10 s; if `Apple TV is awake` is false
  and the room's `CURRENT_SELECTED_DEVICE` is the Apple TV, Room Off.

The room variables as programming conditions are documented [V: C4DOC
"Example: Using room variables"]; the Room object's command labels are K11.
The programming route keeps the stock driver's Menu-tap risks (C3 to C5): the
manual says so.

## 5. Rules that follow

1. **Rooms are acted on only where the dealer listed them**, with
   `Room Automation` On; nothing is guessed, nothing is on by default.
2. **On at wake only when the room is off**; taking a room from another source
   is a separate opt-in, never through a media scene.
3. **Off at sleep only where the Apple TV is still the room's source**, after
   a delay that a quick re-wake cancels.
4. **A wake Control4 caused is not a person's wake** (selection of the Apple
   TV in any room, our own Wake, the proxy's power, inside 20 s), and **a
   wake right after a Control4 Room Off or our own Sleep switches nothing on.**
5. **Never repeat a selection**; re-read the room just before every command
   and verify it after; a command that does not land is reported and counted.
6. **The person wins**: a Room Off or another source within 60 s of our
   select latches that room until the box sleeps again.
7. **First readings are baselines**: start, update, reconnect, new listeners;
   no room or box command at start, update or delete.
8. **The box sleeps when no room uses it** (if enabled), so the next Siri
   Remote press is a real wake; never while any room is still on it.
9. **Every room's selected device is watched**, chosen or not, because a
   wake's cause and the box's other users are in rooms the dealer did not list.
10. **Other drivers and programming are read, never changed**: the stock
    driver's Menu-tap settings are a dealer's change, made by the Windows
    session once the owner chooses.
11. **Everything automatic has a programming twin**: events, variables and
    conditionals fire whether or not `Room Automation` is On.

## 6. Decisions for the owner

These refine the open questions of [`design.md`](design.md) section 4; each
gets an issue labelled `question`.

- **Q8 (R2).** On a wake with the room on another source: recommended **no
  switch** by default (`Switch From Another Source` = No).
- **Q9 (S1).** Room off at sleep only when the Apple TV is still the source:
  recommended **yes**, after **10 s** (0 to 300).
- **Q10 (C1).** Put the box to sleep at a Control4 Room Off when no room uses
  it: recommended **yes**, because otherwise the box stays awake and the next
  wake is never seen. **Q10b:** also when the room leaves the Apple TV for
  another source?
- **Q13 (C2 to C5), new.** Let our driver wake the box when a room selects
  the Apple TV, and have the Windows session turn the stock driver's `Send
  Menu Tap on ON` and `Send Menu Tap/Hold on OFF` off? Recommended **yes**
  after K6: it removes the loop of C4, the false wake of C3 and the playback
  interruptions of C5 at the root.
- **Q14 (R4), new.** Several rooms in `Rooms On At Wake`: allowed with a
  warning (recommended), or one only?
- **Q15 (R6), new.** Linked rooms: skip automatic actions (recommended).

## 7. What must be tested live

Nothing here runs before 2026-12-05; anything that switches the house's room
waits until the owner says the room is free, one step at a time, and restores
what it found. Steps marked **scratch** use a throwaway scratch room with
generic drivers and a probe driver of this project (never the real driver's
file), added and deleted by the Windows session after a backup, as the Hue
probes P9 to P12 did; they need neither the owner nor the Apple TV.

| # | Question | How | Needs |
| --- | --- | --- | --- |
| K1 | The room's variables on 3.4.3: names from `GetDeviceVariables`, values of 1000, 1001, 1002, 1008, 1010, 1026, 1027, 1030 at Watch Apple TV, Watch another source, Listen, Room Off; proxy or protocol ids; first-callback timing | Probe logs every change with ms | scratch first; the house room read-only while the owner picks sources |
| K2 | `SELECT_VIDEO_DEVICE {deviceid = <proxy>}` from Lua: (a) does it select, how fast does 1000 follow; (b) `deviceid` versus `DEVICE_ID`; (c) a device that is not a source of the room; (d) a room already on it: is `ON` sent again | Probe action, log the room and the generic source's commands | scratch; then once in the house room (room free) |
| K3 | `ROOM_OFF {}` from Lua; on a room already off; on a linked room if any exists | as K2 | scratch; then once in the house room |
| K4 | What `SendToDevice(room, "GET_WATCH_DEVICES")` and `"GET_LISTEN_DEVICES"` return on 3.4.3; whether `GetProjectItems` carries rooms' source lists | Probe prints | scratch, read-only |
| K5 | `DEVICE_SELECTOR` with `roomdevice.c4i` and with the stock driver's file as property items: what Composer shows, the Lua value, whether Set creates a visible binding, what a deleted room or device leaves in the value | Probe properties | scratch |
| K6 | The stock driver's Menu taps (v55): (a) does `Send Menu Tap on ON` wake a sleeping box, and how long after 1000 changes; (b) what reaches the box at Room Off with `Send Menu Tap/Hold on OFF`, when, and whether it wakes a box just put to sleep (the C4 loop); (c) does a second selection interrupt playback (C5) | The pyatv prototype on the VM logs the box's power pushes; a probe logs the room's 1000; the owner watches the screen | house room, room free, the owner's eyes |
| K7 | Does the proxy 9002's `POWER_STATE` follow every Control4 `ON` and `OFF`? | Listener on the proxy during K6 | with K6 |
| K8 | HID Sleep and Wake (the prototype) while the room is on and off: any side effect on the TV or receiver (CEC is off by the owner's rule; this checks it) | Prototype commands, the owner's eyes | house room, room free |
| K9 | `OnItemRemoved` and `OnItemNameChanged` payloads for a room and for a device | Probe registers both | scratch |
| K10 | Director start: first callbacks and their order against the Companion connect | Rides with the owner's next controller reboot; blocks nothing | — |
| K11 | The Room object's programming command labels in Composer (for 4.6) | The Windows session reads them, changes nothing | read-only |

K1 to K5 and K9 settle the frame (properties and how commands are sent) and
come first; K6 and K7 decide Q13 and C3's guard; K2 and K3 in the house room
are the first time a driver of this project changes the house's room.

## Sources

Local (read 2026-12-04): the API, Fundamentals, XML and proxy-protocol files
named in each row; `~/c4-tools/drivers-common-public/global/lib.lua`,
`global/msp.lua`, `global/handlers.lua`; `~/projects/c4-hue-driver/docs/`
(`design.md`, `syncbox-wirings-research.md`, `syncbox-probes.md`,
`edge-cases-control4.md`, `scene-rooms-research.md`),
`src/hue_syncbox/syncbox/room.lua`; `~/projects/c4-awolvision-driver/docs/`
(`edge-cases-control4.md`, `c4-av-guidelines.md`,
`research/05-control4-side.md`); this repository's private handoff note.

Web (read 2026-12-04):

- Snap One, `snap-one/docs-driverworks`, `universal_minidrivers/um_driver2.lua`
  (commit `e1fefde`), read with `gh api`.
- Issue #557 of `corytron/c4-hue-driver`, probe comments P9 to P12, read with
  `gh issue view`.
- Control4, "Example: Using room variables",
  https://docs.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/example_using_room_variables.htm
- Control4, Apple TV driver dealer quick-start guide (2021 edition),
  https://docs.control4.com/docs/product/apple-tv-driver/dealer-quick-start-guide/english/latest
- pyControl4 `room` module, https://lawtancool.github.io/pyControl4/room.html
  and https://raw.githubusercontent.com/lawtancool/pyControl4/master/pyControl4/room.py
- `bmrowe/control4-apple-tv`, `driver.lua` (a community Companion-protocol
  Apple TV driver), read with `gh api`.
- Roon community, "Control4 Driver Suggestion" (2019),
  https://community.roonlabs.com/t/control4-driver-suggestion/71100
- c4forums topics 31892 ("apple tv 4k driver adding second room sends menu
  command") and 33135, seen only as search summaries.
