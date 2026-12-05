# Control4 AV guidelines: the checklist for a companion driver

Rule (`CLAUDE.md`, "Control4 AV guidelines"): the driver behaves the way
Control4's own AV devices and rooms do, and follows Control4's published
guidance for function and UI. This file is the checklist that rule points
to. Every row paraphrases one expectation, cites where it comes from, says
why an owner or dealer would notice, applies it to this driver as the
research of 2026-12-04 found it, and gives a status.

This driver is not a display, a receiver or a source of its own. It is a
**companion**: it runs beside Control4's stock Apple TV driver, follows the
Apple TV's real power state over Apple's Companion protocol, turns a room's
video on with the Apple TV when the box wakes and the room off when it
sleeps, puts the box to sleep at Room Off and wakes it when a room picks
it, and sends volume through the box while the Apple TV is the room's
source ([`design.md`](design.md), sections 1 and 3). So the rows that
matter most here are the ones about a driver that selects sources and
turns rooms off (section 3.2) and about volume (section 3.3); most of a
display driver's rows do not apply (section 8).

It was ported on 2026-12-04, with the scaffold (#1), from the AWOL
projector project's display checklist
(`~/projects/c4-awolvision-driver/docs/c4-av-guidelines.md` at `99368f3`,
rows A1 to A92), which follows the shape of the Hue project's lighting
checklist. It was written before any driver code, so every row that applies
reads **Not started**, and every row that cannot apply says why. Section 6
says how the statuses change.

Everything here is in our own words. Only the names of commands,
notifications, capabilities, properties, variables and XML elements are
taken from the sources as they are spelled there.

## Contents

- [1. Sources and short names](#1-sources-and-short-names)
- [2. What the companion is and what it can do](#2-what-the-companion-is-and-what-it-can-do)
- [3. The checklist](#3-the-checklist)
- [4. Where the documentation is silent or contradicts itself](#4-where-the-documentation-is-silent-or-contradicts-itself)
- [5. Probes the checklist waits on](#5-probes-the-checklist-waits-on)
- [6. How to use this checklist](#6-how-to-use-this-checklist)
- [7. Departures](#7-departures)
- [8. What was not carried over from the display checklist](#8-what-was-not-carried-over-from-the-display-checklist)

## 1. Sources and short names

The local copies under `~/c4-tools/reference/` are Snap One's DriverWorks
SDK reference. They are for reading only and never copied into this
repository; every path below was checked to exist on 2026-12-04.

| Short name | Path or URL |
|---|---|
| PP | `~/c4-tools/reference/docs-driverworks-proxyprotocol/source/includes/`. Sub-folders used here: **BP** `116_proxy_and_protocol_best_practices/`, **RXC** `19_receiver_capabilities/`, **RXN** `20_receiver_protocol_notifications/`, **RXP** `21_receiver_proxy_commands/`, **AVC** `8_audio_video_switch_proxy_commands/`, **AMP** `4.5_amplifier_proxy_capabilities/`, **DVD** `16_dvd_player_proxy_commands/`, **NEW** `3_whats_new/` |
| FUND | `~/c4-tools/reference/docs-driverworks-fundamentals/source/includes/` |
| API | `~/c4-tools/reference/docs-driverworks-api/source/includes/` |
| XML | `~/c4-tools/reference/docs-driverworks-xml/source/includes/` |
| COMMON | `~/c4-tools/drivers-common-public/` (Snap One's helper library; read for patterns only, never vendored) |
| C4-ROOM | <https://docs.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/room_connection_types.htm> (a room's end points, the volume end points among them) |
| C4-SEARCH | <https://docs.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/using_the_search_tab.htm> (the Items pane's Search tab) |
| C4-NETTAB | <https://docs.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/using_the_network_tab.htm> (Connections ▸ Network ▸ IP Network) |
| CERT | "Connects with Control4 Certified Overview" (Snap One, 2020), in <https://github.com/snap-one/docs-driverworks/tree/master/driver_certification>, as the AWOL checklist read it (its rows A88 to A90) |
| AWOL | The AWOL projector project's checklist (above), for the dealer pages it read on 2026-12-02 and the contradictions it recorded |
| EC4, ECA | This project's edge-case notes: [`edge-cases-control4.md`](edge-cases-control4.md) and [`edge-cases-appletv.md`](edge-cases-appletv.md) |
| CP, CF, HW | This project's research: [`research/companion-protocol.md`](research/companion-protocol.md), [`research/crypto-feasibility.md`](research/crypto-feasibility.md), [`research/hardware-2026-12-04.md`](research/hardware-2026-12-04.md) |

Markers used in the rows:

- **[assumed]**: an inference that a probe or a hardware test (section 5)
  must settle.
- **REPORTED**: taken from Snap One's sample or library code, a community
  driver or a sibling project, not from Control4's documentation.
- **OWNER**: a rule of the owner's (`CLAUDE.md`, [`design.md`](design.md)
  section 4), recorded beside Control4's guidance where the two meet.

## 2. What the companion is and what it can do

The facts every row's "This driver" column applies, from the research of
2026-12-04 (the box: an Apple TV 4K, 3rd generation, on tvOS 27.2.1).

| Need | What the companion has | Source |
|---|---|---|
| Its place | Beside Control4's stock Apple TV driver (placeholder device id 9001) and its `media_player` proxy (9002), which keep navigation, IR fallback, the Navigator's Apple TV screen and Halo voice. The companion sends no navigation and never replaces the stock driver. | design.md §1; OWNER Q13 |
| The box's power | Pushed by the box over a Companion connection: `TVSystemStatus` 1 asleep, 3 awake (2, screensaver, expected and not yet seen). A state request is answered at connect, so the state is known without waiting for a push. The connection survived light sleep in the test. | HW |
| Waking and sleeping the box | Companion HID 13 (wake) and 12 (sleep). Our sleep shows up 0.16 s later, our wake about 5 s later; a wake with the Siri Remote also reports about 5 s after the press. | HW |
| Volume | Companion HID 8 (up) and 9 (down), each a press and a release, moved the receiver one step each on the house; the box sends no reply. No volume level and no mute state can be read back; a mute command is not verified [assumed]. How the box reaches the receiver (HDMI-CEC volume or its own IR learning) is not yet read on the box (T1). | HW; design.md §4 Q6, Q12 |
| A room's state | Room variable 1000 (`CURRENT_SELECTED_DEVICE`, the proxy id; 0 when the room is off) through a documented variable listener. No documented API lists the rooms in which a device is a source, so the dealer picks them. | EC4 §1 |
| Acting on a room | `SELECT_VIDEO_DEVICE` and `ROOM_OFF` sent to the room: both in Snap One's own sample or library code, neither in the API reference, neither yet sent on the house (K2, K3). | EC4 §2.1 |
| Finding the box | Its mDNS identity (`rpMRtID` in the Companion TXT record), queried from the controller; no address typed, an address property only as the dealer's fallback. No SDDP. | design.md §3 item 3; CP §1 |
| Pairing | HAP pair-setup once with a PIN the TV shows, then pair-verify on every connect; the crypto runs on the controller (native calls where a self-test passes, our own Lua otherwise). The box must have Allow Access at "Everyone on the Same Network". | CP §5, §6; CF; HW |
| Not available | Now playing and apps (the stock driver's, or later); switching the TV or the receiver itself (no CEC, by the owner's rule); starting the screensaver remotely (refused by the box). | HW; design.md "Later" |
| The house | A receiver is the room's audio end point; the Apple TV's sound goes to it only. One room per companion device, one companion device per box. | design.md §4 Q3, Q12 |

## 3. The checklist

Columns: **Id** (never reused or renumbered); **Requirement** (our words);
**Source**; **Why it matters** (to an owner or a dealer); **This driver**
(how it applies, given section 2); **Status**.

### 3.1 Proxy contract

| Id | Requirement | Source | Why it matters | This driver | Status |
|---|---|---|---|---|---|
| G1 | Declare at most one proxy, and keep that choice (one or none) for the life of the driver: Director creates a proxy and its bindings only when a device is added, so adding, removing or changing one in an update corrupts the projects that hold it. | FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md`; XML `15_common_xml/_31-proxies.md`, `_32-proxy.md` | A wrong choice can only be fixed with a second driver and a re-install, which loses the pairing, every binding and every programming line. | The skeleton has no proxy ([`scaffold-design.md`](scaffold-design.md), section 4). Volume (B) puts the driver in the room's volume path, which takes a proxy that carries volume (a receiver, amplifier or audio/video switch proxy [assumed]) or another route the v1 contract finds; settled before the first device exists anywhere. | Not started |
| G2 | Take proxy commands in `ReceivedFromProxy` on the proxy binding, and programming commands and Composer actions in `ExecuteCommand` (actions arrive as `LUA_ACTION`). | API `25_proxy/_5-ReceivedFromProxy.md`; API `5_director_command/_1-ExecuteCommand.md` | Navigator, programming and Composer must reach the box by one path, or their commands race. | One queue for everything sent to the box (HID wake, sleep, volume). | Not started |
| G3 | For each proxy command it receives, send the documented notification for what happened, from the device's own answer; Director ignores a notification for which no command was sent. | PP BP `_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md` | A Navigator that never learns the state may keep sending the wrong command. | The box answers no volume press (HW): no notification claims a level or a mute state it never reported. | Not started |
| G4 | Send notifications with `C4:SendToProxy` on the proxy binding; a notification without parameters still passes an empty table. | API `25_proxy/_6-SendToProxy.md` | A malformed notification is dropped without a word. | Only if G1 gives the driver a proxy. | Not started |
| G5 | Accept any command name, including names the proxy pages leave out, and log an unknown one at debug level instead of failing. | PP RXP and AVC (the command lists differ between proxies) | Navigators send names no page lists; a driver that errors on them breaks buttons. | Every command the chosen proxy may send that the companion does not carry out is logged with its reason. | Not started |

### 3.2 Room logic: a driver that turns rooms on and off

| Id | Requirement | Source | Why it matters | This driver | Status |
|---|---|---|---|---|---|
| G6 | Source selection and pathing belong to Control4's own UI and algorithms; a driver selecting sources by itself is discouraged. A driver that does so anyway lets the dealer set it up on its Properties page, naming the room, and the behaviour can be switched off: never forced. | PP BP `_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md` | This is the whole of the companion's room feature: done against this row, it fights the dealer's programming. | Every room action is opt-in per room and off by default: the dealer lists the rooms and turns room automation on (EC4 §2.4, §4.1, rule 1 of §5). | Not started |
| G7 | A change made outside Control4 does not move the room: Director ignores AV notifications it did not ask for and never runs its pathing backwards. | PP BP `_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md` | A box woken by the Siri Remote leaves the room off unless something acts on purpose. | The companion is that purpose, under G6's switch; it sends no proxy notification to make the room follow, only room commands (G9). | Not started |
| G8 | Read a room through documented calls: a listener on the room's variable 1000 (`CURRENT_SELECTED_DEVICE`); its first callback is a reading, not a change; the value is read again just before acting. | API `36_variable/_10-RegisterVariableListener.md`, `_9-OnWatchedVariableChanged.md`, `_12-ListofRoomVariables.md`, `_5-GetDeviceVariable.md` | A first reading taken for a change, or a stale value, switches a room nobody touched. | EC4 §1.3 (the first callback is a baseline) and §2.3 (re-read before sending; nothing sent when the room already holds the target). | Not started |
| G9 | Act on a room only with commands Control4's own code sends, and verify each by watching variable 1000 afterwards: `SELECT_VIDEO_DEVICE` (Snap One's minidriver sample) and `ROOM_OFF` (Snap One's helper library) are not in the API reference; `C4:SendToDevice` returns nothing and confirms nothing. | API `32_serial_network_device/_19-SendToDevice.md`; FUND `21_universal_minidrivers/_1-OVERVIEW.md`; COMMON `global/msp.lua` (REPORTED) | A command that does not land, or lands twice, leaves the room wrong with no trace. | EC4 §2.1 to §2.3: each command checked within a few seconds, a miss reported (status, last action, an event) and counted towards the flap cap; tested in a scratch room first (K2, K3). Using commands outside the API reference may need a departure (section 7). | Not started |
| G10 | Control4's own precedent for a driver changing a room's source is narrow and property-gated: its minidriver switcher acts only in rooms already on a related source. | FUND `21_universal_minidrivers/_1-OVERVIEW.md` | Taking a room away from what someone is watching is the worst surprise a driver can make. | A wake turns a listed room on only when it is off; it never switches away from another source (OWNER Q8). | Not started |
| G11 | Turn a room off only where this source is still the room's source: Snap One's media library sends `ROOM_OFF` only to rooms whose current service is its own. | COMMON `global/msp.lua` (REPORTED); EC4 §2.4 | A sleep that turns off a room now on cable TV ends someone else's show. | A sleep turns the room off only while the Apple TV is still its source, after the dealer's delay (2 s, OWNER Q9 as changed on 2026-12-04, #19). | Not started |
| G12 | Whatever the driver does to a room by itself, a dealer can also do in programming, so that automation can stay off and the dealer keeps control: the driver's events, variables and conditionals carry what the room logic uses. | PP BP `_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md` (the dealer's own programming as the alternative); FUND `10_conditionals/_1-OVERVIEW.md` | Dealers with their own rules for a room switch the automation off and still need the signals. | EC4 §4.6 (the programming route) and K11 (the Room object's command labels read in Composer). | Not started |
| G13 | Do not fight the other drivers in the path: pathing sends the source's own driver its commands, and a driver that repeats a selection repeats them. | PP BP `_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md`; EC4 cases C1 to C6 | A second selection repeats `ON` to the stock driver, whose Menu tap exits what is playing; its taps at Room Off can wake a box the companion put to sleep: a loop. | Never repeat a selection; guards for a wake Control4 caused; the stock driver's two Menu tap settings off (OWNER Q13). A loop between the two drivers is a bug (`CLAUDE.md`). | Not started |
| G14 | Each driver in the path handles its own proxy's commands and notifications; another driver does not speak for it. | PP BP `_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md`; DVD `_27-OFF.md`, `_28-ON.md` (what `ON` and `OFF` mean for a source proxy) | Two drivers reporting one box's power would disagree in Composer and on Navigators. | The stock driver keeps the Apple TV's `media_player` proxy (9002); the companion sends it nothing and shows the box's real power on its own surfaces. What Director sends that proxy at a selection and at Room Off is K7's question [assumed]. | Not started |
| G15 | Linked rooms and media scenes change what a room's variables say and what Room Off does. | API `36_variable/_12-ListofRoomVariables.md` (the room variables); EC4 §1.2 | A linked room turned on or off with its partner is the dealer's design, not a stray. | Act anyway (OWNER Q15); the variables that say a room is linked or in a media scene are shown, never decisive (EC4 §1.2). | Not started |
| G16 | The dealer chooses the rooms: no documented call lists the rooms in which a device is a source, and the driver's room picker is a device selector of rooms. | EC4 §1.4; FUND `15_composerpro_interface_into_the_sdk/_3.1-DEVICESELECTOR.md`; XML `20_properties/_55-multiselect.md` | A guessed room list acts where nobody asked it to. | Room pickers in the properties (EC4 §4.1), tested in a scratch room (K5). | Not started |

### 3.3 Volume while the Apple TV is the room's source

| Id | Requirement | Source | Why it matters | This driver | Status |
|---|---|---|---|---|---|
| G17 | A room's volume goes to the device the dealer set as its volume end point (video and audio volume are set per room, not per source). | C4-ROOM (as read by EC4 and AWOL) | The device that gets volume is the dealer's choice in the room's connections, not the driver's. | To send volume through the box, the companion must be the room's video volume end point, or reach it another way the v1 contract finds; the manual says how the dealer sets it. | Not started |
| G18 | Volume and mute commands come as steps (`PULSE_VOL_UP`, `PULSE_VOL_DOWN`), ramps (`START_VOL_UP` … `STOP_VOL_UP` and the down pair), a level (`SET_VOLUME_LEVEL`) and mute (`MUTE_ON`, `MUTE_OFF`, `MUTE_TOGGLE`); handle what the capabilities claim (G19) and log the rest. | PP RXP `_36-PULSEVOLDOWN.md`, `_37-PULSEVOLUP.md`, `_63-STARTVOLDOWN.md`, `_64-STARTVOLUP.md`, `_77-STOPVOLDOWN.md`, `_78-STOPVOLUP.md`, `_49-SETVOLUMELEVEL.md`, `_12-MUTEOFF.md` to `_14-MUTETOGGLE.md`; AVC `_36-PULSEVOLDOWN.md`, `_37-PULSEVOLUP.md`, `_53-SETVOLUMELEVEL.md`, `_14-MUTEOFF.md` to `_16-MUTETOGGLE.md` | Volume is a room's most used control; a half-working one is worse than none. | Steps map to HID 8 and 9 (HW); a ramp is a paced repeat of steps; a level cannot be set; mute is unverified. | Not started |
| G19 | Capabilities say which volume controls exist (`has_up_down_volume_control`, `has_discrete_volume_control`, `has_discrete_mute_control`, `has_toggle_mute_control`); claim only what works. | PP RXC `_19-HASUPDOWNVOLUMECONTROL.md`, `_13-HASDISCRETEVOLUMECONTROL.md`, `_11-HASDISCRETEMUTECONTROL.md`, `_15-HASTOGGLEMUTECONTROL.md`; AMP (the same flags) | Each claimed capability puts a control in front of the owner; a dead slider says the system is broken. | Up and down only, unless a hardware test shows a mute that works. | Not started |
| G20 | Send `VOLUME_LEVEL_CHANGED` and `MUTE_CHANGED` only from what the device reported. | PP RXN `_10-VOLUMELEVELCHANGED.md`, `_6-MUTECHANGED.md`; PP BP `_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md` | The Navigator's slider and mute icon follow these. | The box reports neither (HW): neither is sent. | Not started |
| G21 | `throttled_vol_ms_rate` sets how often the OS 3 Navigator's volume slider sends while dragged (750 ms by default; under 200 ms is not recommended): set it to what the device can absorb. | PP BP `_4-OS3NAVIGATORUIANDVOLUMECONTROL.md` | Too fast queues stale steps, and the volume keeps moving after the finger stops. | The box gives no answer to pace by (HW); the rate comes from a measured step on the house. | Not started |
| G22 | A ramp started by `START_VOL_*` stops at its `STOP_VOL_*`, and never runs on if the stop is lost. | PP RXP `_63`, `_64`, `_77`, `_78` (the start and stop pairs) | A lost stop that leaves the volume climbing is a real hazard to ears and speakers. | A ramp is bounded in time and in steps, whatever arrives. | Not started |
| G23 | Volume for a room whose source is not the Apple TV goes where it went before the companion was installed. | C4-ROOM; design.md §1 B | Taking over a room's volume for every source would break the other sources. | The v1 contract decides how: passing volume on to the receiver while another source plays, or a binding that only applies with the Apple TV. | Not started |
| G24 | Nothing relies on HDMI-CEC; Control4 is the source of truth. | OWNER (`CLAUDE.md`) | A CEC path breaks with a receiver setting nobody in Control4 can see. | The box's path to the receiver is T1's question: if it is CEC volume, volume through the box rests on CEC, and that is written down as a departure or dropped (section 7). | Not started |

### 3.4 Connections and the network

| Id | Requirement | Source | Why it matters | This driver | Status |
|---|---|---|---|---|---|
| G25 | Binding ids stay in their documented ranges and types (control, proxy, audio and video, network, room). | FUND `11_connections/_1-OVERVIEW.md`; XML `15_common_xml/_34-connections.md` | A binding outside its range misbehaves in ways nobody can predict. | Whatever G1 and G17 add. | Not started |
| G26 | A room connection uses id 7000 and the classes of what it carries (`VIDEO_SELECTION`, `AUDIO_SELECTION`, `AUDIO_VOLUME`); Composer's automatic room binding expects that id. | PP BP `_2-AUTOBINDINGSANDTVDRIVERS.md`; XML `15_common_xml/_34-connections.md` | Auto-binding saves the dealer a step and a mistake. | Only if the volume route of G17 needs a room connection. | Not started |
| G27 | Network I/O through documented calls: a TCP client object for a long-lived connection, a dynamic network binding for UDP; a device on a static binding is addressed by the dealer on Composer's Network tab. | API `14_lua_tcp_client/_1-Overview.md`; API `32_serial_network_device/_1-CreateNetworkConnection.md`, `_25-NetPortOptions.md`, `_23-NetConnect.md`, `_20-SendToNetwork.md`; C4-NETTAB (as read by AWOL) | A device that needs an address the dealer cannot see on the Network tab is hard to support. | The Companion connection is a TCP client; the mDNS query a dynamic UDP binding to the multicast group (CP §1.4, to be proved on the controller); no static binding unless the fallback address needs one. | Not started |
| G28 | Suppress connection events, so that Director does not fire device online and offline events that make rooms clear their media cache. | API `7_event/_8-SupressingSystemEvents.md`; API `32_serial_network_device/_23-NetConnect.md` | A connection that comes and goes would make every room's media lists flicker. | Applies to the mDNS binding and any static binding. | Not started |
| G29 | Report a network binding's state with `C4:SetBindingStatus`, or Composer's network tools show it offline. | API `32_serial_network_device/_17-SetBindingStatus.md` | The dealer reads the binding's state first when something fails. | Only for a binding the driver declares. | Not started |
| G30 | Connections may only be added in an update, never removed, retyped or redefined. | FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md` | A removed connection breaks every project that bound it. | Part of the frame settled before the first install ([`release-checklist.md`](release-checklist.md), section 0). | Not started |

### 3.5 Composer surface

| Id | Requirement | Source | Why it matters | This driver | Status |
|---|---|---|---|---|---|
| G31 | Fill the driver's header (`<name>`, `<manufacturer>`, `<model>`, `<creator>`, `<created>`, `<modified>`, `<version>`); Composer's Search tab shows manufacturer and model, and dealers filter by them. | XML `15_common_xml/_20-manufacturer.md`, `_20.1-name.md`, `_20.2-model.md`, `_15-creator.md`, `_21.1-created.md`, `_24-modified.md`, `_25-version.md`; C4-SEARCH (as read by AWOL) | A dealer must never take this driver for Control4's own Apple TV driver. | "Apple TV Power Companion", manufacturer "corytron (community)" ([`scaffold-design.md`](scaffold-design.md), section 1). | Not started |
| G32 | `composer_categories`, `controlmethod` IP and the `control` type match what the driver is. | XML `15_common_xml/_100-composercatagories.md`, `_29-controlmethod.md`, `_28-control.md` | Dealers find drivers by category. | Audio/Video; IP. | Not started |
| G33 | Information rows are read-only; editable rows carry a tooltip. | XML `20_properties/_10-property.md`, `_25-readonly.md`, `_30-tooltip.md`; FUND `15_composerpro_interface_into_the_sdk/_1-PROPERTIES.md` | An editable status row invites edits that do nothing. | The rows of EC4 §4.1 and §4.2. | Not started |
| G34 | `Driver Version` shows the build; on a controller too old for the driver, the driver says so there. | XML `20_properties/_10-property.md`; COMMON `global/msp.lua` (pattern only) | The first thing support asks for. | `<build>` or `<build>-dev` ([`scaffold-design.md`](scaffold-design.md), section 4). | Not started |
| G35 | A logging switch; Director's log for what must keep its order. | FUND `15_composerpro_interface_into_the_sdk/_1-PROPERTIES.md`; API `13_log/_1-Debuglog.md`, `_2-Errorlog.md` | Support needs the log without a new build. | `Debug Mode` Off and On, the owner's other drivers' convention. | Not started |
| G36 | Status texts say what is wrong and what to do, short enough for Composer's column. | XML `20_properties/_25-readonly.md`; FUND `15_composerpro_interface_into_the_sdk/_1-PROPERTIES.md` | "Error" helps nobody; "set Allow Access on the Apple TV" does. | Allow Access, pairing refused, box not found, box asleep, a room left alone and why (EC4 §4.2, ECA §5). | Not started |
| G37 | A password property shows asterisks but is not protected: anyone who can print the driver's properties can read it. Keep secrets out of properties; persist them as driver data. | FUND `15_composerpro_interface_into_the_sdk/_1-PROPERTIES.md`; FUND `24_persisting_driver_data/_1-PERSISTINGDRIVERDATA.md`; API `26.5_persistence/_4-PersistSetValue.md` | A pairing key in a property is a key anyone with Composer can copy. | The pairing's keys in persisted driver data only, never in a property or a log line (design.md §3 item 5). | Not started |
| G38 | Property mechanics: the driver's own `C4:UpdateProperty` does not call `OnPropertyChanged`; a row can be hidden with `C4:SetPropertyAttribs`. | API `24_properties/_3-OnPropertyChanged.md`, `_4-SetPropertyAttribs.md`, `_5-UpdateProperty.md` | A row that reacts to its own update loops. | Generic. | Not started |
| G39 | Actions are for installation and set-up, not daily use; if any has a `sort_order`, all do, each unique. | FUND `15_composerpro_interface_into_the_sdk/_6-ACTIONS.md`; XML `30_actions/_45-sortorder.md` | Daily controls belong where owners are, not in Composer. | Pairing, forgetting a pairing, using the box found (EC4 §4.5, ECA case B4). | Not started |
| G40 | The Documentation tab ships in the package under `www/` and is named by `<documentation>`; Control4's update guidance suggests a changelog in it. | XML `15_common_xml/_70-documentation.md`; FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md` | The dealer's manual is where the installation requirements live (Allow Access, the stock driver's Menu tap settings). | `www/documentation.html` with the changelog at its end ([`changelog-design.md`](changelog-design.md), section 3). | Not started |
| G41 | `print` goes to the Lua tab, not always in order, and only while that tab is open; Director's log keeps order. | API `9_helper/_14-print.md`; FUND `15_composerpro_interface_into_the_sdk/_7-LUA.md` | A dealer's report is only as good as its log. | Generic. | Not started |
| G42 | Icons: a small and a large icon shipped in the package; without them the proxy's or a default icon shows. | FUND `19_driver_icon_management/_1-DRIVERICONMANAGEMENT.md` | The icon is how the device is found in a long list. | A generic picture, never Apple's logo or product art (NOTICE). | Not started |
| G43 | Device pickers in properties name another device (the stock Apple TV device) or rooms, single or multiple. | FUND `15_composerpro_interface_into_the_sdk/_3.1-DEVICESELECTOR.md`; XML `20_properties/_55-multiselect.md` | A picker cannot be mistyped; a typed id can. | `Apple TV` and the room lists of EC4 §4.1 (K5 reads what Composer shows). | Not started |

### 3.6 Programming surface

| Id | Requirement | Source | Why it matters | This driver | Status |
|---|---|---|---|---|---|
| G44 | Events have fixed ids, a description holding `NAME`, a `sort_order`, and fire with `C4:FireEvent` or `C4:FireEventByID`, never in `OnDriverInit`. | XML `40_events_xml/_1-INTRODUCTION.md`, `_15-id.md`, `_25-description.md`; FUND `12.5_Events/_10-SORTINGEVENTSINCOMPOSERPRO.md`; API `7_event/_3-FireEvent.md`, `_4-FireEventByID.md` | Dealer programming refers to events by id. | The events of EC4 §4.3. | Not started |
| G45 | Variables are added in `OnDriverInit`, always in the same order; BOOL values are "1" and "0"; `C4:SetVariable` only after init. | API `36_variable/_1-AddVariable.md`, `_7-SetVariable.md`; FUND `28_api_specific_info/_2-DRIVERINIT.md` | A reordered list re-points every programming line. | The variables of EC4 §4.4. | Not started |
| G46 | Conditionals answer in `TestCondition`; types include ROOM; dynamic conditionals need OS 4.1. | FUND `10_conditionals/_1-OVERVIEW.md`, `_4-USINGTHETESTCONDITIONFUNCTION.md`, `_9-XMLINAROOMTYPECONDITIONAL.md` | "If the Apple TV is awake" is what dealers write. | The static set of EC4 §4.4. | Not started |
| G47 | Commands keep stable names and parameters, with `NAME` and parameter placeholders in their descriptions. | FUND `9_commands/_1-COMMANDS.md` | Renaming a command silently breaks programming. | `Wake`, `Sleep`, pause and resume room automation (EC4 §4.5); no "select in room" command, since Composer's own room commands do that. | Not started |
| G48 | Programming texts read as a sentence after "When" or "If", in Control4's words. | XML `40_events_xml/_25-description.md`; FUND `10_conditionals/_1-OVERVIEW.md` | Dealers scan long lists; consistent words are how they find things. | "Woke", "Went To Sleep", never "remote" for a wake the driver cannot attribute (EC4 §4.4). | Not started |
| G49 | Events fire for real changes only: never for a first reading after a start, an update or a reconnect. | PP BP `_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md` (changes made outside Control4 are the driver's to report on its own surfaces); EC4 case L2 | A Director restart that fires "Woke" turns rooms on at night. | Baseline readings set state silently (EC4 §4.3). | Not started |

### 3.7 Behaviour

| Id | Requirement | Source | Why it matters | This driver | Status |
|---|---|---|---|---|---|
| G50 | Detect a dead link with a light heartbeat; after missed answers treat the device as unreachable and reconnect; a command sent meanwhile fails unless the driver keeps it. | FUND `23_command_handling_and_dropped_connections/_1-COMMANDHANDLINGANDDROPPEDCONNECTIONS.md` | A silent dead link means the next wake is never seen. | One liveness request every 15 s while awake, nothing while asleep (OWNER Q16); a box last seen asleep is not contacted on a timer (design.md §3 item 4). | Not started |
| G51 | Be polite to the device: one request in flight, poll no more than needed, no fast repeating timers (Director skips timers when it falls behind). | FUND `23_command_handling_and_dropped_connections/_1-COMMANDHANDLINGANDDROPPEDCONNECTIONS.md`; API `34_timer/_1-SetTimer.md` | A busy driver slows every other driver on the controller. | Pushed events first; each poll's cadence and reason in the contract (OWNER: minimize polling). | Not started |
| G52 | Never block Director: network I/O through callbacks, waits through timers, never a loop that spins. | API `14_lua_tcp_client/_1-Overview.md`; API `34_timer/_1-SetTimer.md` | Director runs every driver; one that blocks freezes them all. | SRP's modular exponentiation takes about 2.3 s in plain Lua on the VM: run in timer slices where no native call does it (CF §6, §8). | Not started |
| G53 | Initialise in two steps: `OnDriverInit` only for what the safe-usage table allows, the rest in `OnDriverLateInit`, by init type. | FUND `28_api_specific_info/_2-DRIVERINIT.md`; API `22_miscellaneous/_25.2-SafeUsageTable.md` | Calls made too early fail differently on different OS versions. | Variables in init; listeners, timers, the connection and the mDNS query in late init (`C4:RoomGetId` is unsafe in init: EC4 §1.1). | Not started |
| G54 | After a start or an update, learn the device's state and do not act on it. | PP BP `_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md` (commands come from Control4's UI); FUND `24_persisting_driver_data/_1-PERSISTINGDRIVERDATA.md` (runtime state is not kept) | A power cut at night must never turn a room on. | The first reading after a start, an update or a reconnect never turns a room on (design.md §3 item 4). | Not started |
| G55 | Clean up in `OnDriverDestroyed`: cancel timers, close connections. | API `22_miscellaneous/_24-OnDriverDestroyed.md`; FUND `28_api_specific_info/_3-DRIVERINIANDDESTRUCT.md` | A connection left open across an update can hold the device. | The Companion connection, the mDNS binding, every listener and timer ([`dev-loop.md`](dev-loop.md#gotchas-learned-on-hardware)). | Not started |
| G56 | Persist settings, not runtime state; do not write persisted values for nothing. | FUND `24_persisting_driver_data/_1-PERSISTINGDRIVERDATA.md`; API `26.5_persistence/_4-PersistSetValue.md` | Persisted runtime state comes back wrong after a restart. | The pairing and the box's identity persisted; the last power state never (design.md §3 item 5). | Not started |
| G57 | While the device is unreachable, say so (status, a variable, an event) and drop what can no longer be done, with a reason. | FUND `23_command_handling_and_dropped_connections/_1-COMMANDHANDLINGANDDROPPEDCONNECTIONS.md` | The dealer must see at a glance that the box does not answer. | Offline, asleep and not found are told apart where the box allows (ECA §1.2, §5). | Not started |
| G58 | Follow the device when its address changes. | API `32_serial_network_device/_16-SetBindingAddress.md`, `_28-OnNetworkBindingChanged.md` (for a static binding) | A DHCP change otherwise leaves a dead device. | Found again by its mDNS identity before each connect; the address is only a cache (design.md §3 item 3). | Not started |
| G59 | Use the controller's documented crypto calls where they exist, check them at run time, and fall back to the driver's own code. | API `6_encryption/_9-Hash.md`, `_10-HMAC.md`, `_8-GetSupportedDigests.md` | A call that exists on one OS and not on another must not break pairing. | A self-test per primitive at start, native where it passes, our Lua otherwise (CF §8, §9); lua-openssl only from OS 3.4.1. | Not started |

### 3.8 Updating a released driver

| Id | Requirement | Source | Why it matters | This driver | Status |
|---|---|---|---|---|---|
| G60 | Never remove, renumber, rename or retype events, commands or variables; adding is safe; variables keep their creation order. | FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md`; API `36_variable/_1-AddVariable.md` | Dealer programming refers to them by id or name. | Frozen at the first install with the frame ([`release-checklist.md`](release-checklist.md), section 0). | Not started |
| G61 | Properties may be added and removed between versions; retype one with care. | FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md` | A retyped property can lose its stored value [assumed]. | Generic. | Not started |
| G62 | Keep the Lua engine (the `jit` attribute) the same in every update. | FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md`; FUND `7_driverworks_and_luajit/_1-OS3LUAJIT.md`; XML `15_common_xml/_71-script.md` | A switch reloads the driver and loses its state for a while. | Fixed in the first release. | Not started |
| G63 | Raise `<version>` and the modified date with every build, and keep a changelog in the documentation. | FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md`; XML `15_common_xml/_24-modified.md`, `_25-version.md` | A dealer compares versions to know what is installed. | `<version>` is the commit count; the changelog at the end of the Documentation tab ([`changelog-design.md`](changelog-design.md)). | Not started |
| G64 | Declare a minimum OS; check the OS at run time too; know which features are newer than the minimum. | FUND `14_updating_released_drivers/_1-UPDATINGRELEASEDDRIVERS.md`; API `9_helper/_9.5-getroomid.md` (an example of a 4.1 call) | A call missing on an older OS fails at the worst moment. | 3.3.0 as the skeleton's stand-in ([`scaffold-design.md`](scaffold-design.md), section 4); lua-openssl from 3.4.1, `C4:GetRoomID` and dynamic conditionals from 4.1 (EC4 §1.1). | Not started |
| G65 | New hardware or a new control protocol gets a new driver with its own name and file name, not an update. | FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md` | Existing installs keep working untouched. | Replacing the stock driver one day would be a new driver, not an update of this one (design.md "Later"). | Not started |
| G66 | Update in place: every binding, property and programming line is kept; deleting and re-adding loses them. | FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md` | A re-add means re-binding, re-programming and here re-pairing. | The manual says so ([`composer-checklist.md`](composer-checklist.md), step 2). | Not started |
| G67 | `<replaces>` makes Director remove the named driver from the project without warning. | XML `15_common_xml/_33.5-replaces.md` | It would delete the stock Apple TV driver, with its bindings and programming, from a dealer's project. | Never declared: the companion runs beside the stock driver ([`scaffold-design.md`](scaffold-design.md), section 1). | Not started |
| G68 | Automatic driver updates work only for drivers in Control4's online database. | FUND `14_updating_released_drivers/_1-UPDATINGRELEASEDDRIVERS.md` | Certified drivers get fixes without a visit. | The driver ships as GitHub releases installed by hand. | Not applicable, because the driver is not in Control4's online database |

### 3.9 What Control4 certifies

| Id | Requirement | Source | Why it matters | This driver | Status |
|---|---|---|---|---|---|
| G69 | Certified IP drivers implement SDDP, Snap One's discovery protocol, which the device itself speaks. | CERT | A certified device shows itself on the Network tab. | The Apple TV speaks Bonjour (mDNS), not SDDP; the driver finds it by its mDNS identity (G58). | Not applicable, because the Apple TV does not speak SDDP |
| G70 | Certification needs an agreement, hardware samples and a driver submitted to Snap One. | CERT | The mark, the Certified Only filter and support coverage come with it. | A personal, open-source driver for a device whose maker takes no part. | Not applicable, because the driver is not submitted for certification |
| G71 | Never claim certification, the "Connects with Control4" mark or any affiliation, with Control4 or with Apple. | CERT; C4-SEARCH | A false claim misleads dealers and owners. | Texts say what the driver is, an independent companion to Control4's own Apple TV driver, and keep NOTICE's trademark and non-affiliation lines (`CLAUDE.md`, Licensing). | Not started |

**Totals (71 rows):**

| Status | Rows |
|---|---|
| Not started | 68 |
| Not applicable | 3 (G68, G69, G70) |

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
   ([`composer-remote.md`](composer-remote.md), rule 10).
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

## 5. Probes the checklist waits on

The Control4-side probes K1 to K11 are those of
[`edge-cases-control4.md`](edge-cases-control4.md), section 7; the Apple TV
tests T1 to T18 those of [`edge-cases-appletv.md`](edge-cases-appletv.md),
section 7; the crypto probes those of
[`research/crypto-feasibility.md`](research/crypto-feasibility.md), section
9. Anything that switches the house's room or the Apple TV waits until the
owner says the room is free (`CLAUDE.md`).

| Probe | Question | Rows |
|---|---|---|
| K1 | The room's variables on 3.4.3, their names and values, first-callback timing | G8, G15 |
| K2 | `SELECT_VIDEO_DEVICE` from Lua: does it select, how fast does 1000 follow, which key, a repeated selection | G9, G10, G13 |
| K3 | `ROOM_OFF` from Lua, on a room already off, on a linked room | G9, G11, G15 |
| K5 | Device pickers of rooms and of the stock driver's devices in Composer | G16, G43 |
| K6 | The stock driver's Menu taps at a selection and at Room Off | G13 |
| K7 | Does the stock proxy's power state follow Control4's `ON` and `OFF` | G14 |
| K10 | Director's start: first callbacks against the Companion connect | G49, G54 |
| K11 | The Room object's programming command labels | G12 |
| T1 | The box's settings, its volume control mode among them (CEC or IR to the receiver) | G24 |
| T6, T7 | Power pushes and their timing (run 2026-12-04, [`research/hardware-2026-12-04.md`](research/hardware-2026-12-04.md)) | G49, G50 |
| Volume | HID 8 and 9 reach the receiver (run 2026-12-04, same note); a measured step for the slider rate; mute | G18 to G21 |
| Crypto | Which native primitives the controller offers and whether each passes its self-test | G52, G59 |
| mDNS | A multicast query from the controller receives the box's answer | G27, G58 |

## 6. How to use this checklist

- **Every feature contract** under `docs/` (the v1 contract first) has a
  section headed "Control4 guidelines". It lists the row ids the feature
  touches and says for each one either how the feature meets it, that the
  feature leaves it unchanged, or that the feature departs from it.
- **A departure is allowed only where the Apple TV, its protocol or
  Control4's documented API cannot do what Control4 expects.** It is
  written down with its reason (a fact from section 2 with its source) in
  section 7, numbered D1, D2 and so on, never reused. A departure for any
  other reason is the owner's decision and says so.
- **Every brief** for work on the driver's Control4 surface names the rows
  that apply and tells its agent to read this file and the sources in
  section 1.
- **Status values.** Every row that applies starts as Not started. Once the
  v1 contract exists, a row reads Designed (the contract says how it is
  met), Designed, pending (a named probe or owner question may change how),
  or Departure (section 7). Once code exists: Meets (with evidence: a
  `file:line`, a spec or a hardware record), Partial, Gap or Not
  applicable. The pull request that changes a row's status updates the row
  in the same pull request. Hardware findings move an [assumed] to
  verified, with the date and where they are recorded
  ([`status.md`](status.md) or the issue).
- **Ids are never reused or renumbered.** A new row takes the next free
  number; a row that stops applying stays, marked Not applicable with the
  reason. When Snap One updates the proxy documents or the room guidance,
  re-read them and add rows for new guidance.

## 7. Departures

None yet. The v1 contract decides each of these candidates, and either
removes it or writes it here with its reason:

- **Room commands outside the API reference** (G9): `SELECT_VIDEO_DEVICE`
  and `ROOM_OFF` are Snap One's own practice but not documented; the
  alternative that stays inside the documentation is events and variables
  that dealer programming acts on (G12).
- **Reading the room to decide what the box does** (waking it when a room
  picks it, putting it to sleep when no room uses it): not pathing, and it
  moves no room, but it is a driver acting on another device's behalf;
  EC4 §2.4 records it as a departure, opt-in like the rest.
- **Volume through the box resting on CEC** (G24), if T1 shows that the box
  reaches the receiver by HDMI-CEC volume: an owner's rule rather than
  Control4's, so keeping it is the owner's decision.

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
