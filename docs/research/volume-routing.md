# Volume through the Apple TV: how a Control4 room routes volume (research for B, #13)

> **Read-only desk research, 2026-12-04 (agent V for the v1 contract,
> [`v1-design.md`](../v1-design.md) §3.7).** Nothing on the controller, in
> Composer or on the Apple TV was touched. It answers how a room picks the
> device that gets its volume, which proxy and binding a driver needs to be
> that device, how a driver could pass volume on to the receiver, how routing
> follows the room's source, and what goes wrong. It ends with a recommended
> design and the live tests that settle it. The owner's goal is
> [`design.md`](../design.md) §1 B and §4 Q6 and Q12; the hardware facts are
> in [`hardware-2026-12-04.md`](hardware-2026-12-04.md); the guideline rows
> (G1, G17 to G26, G30) are in [`c4-av-guidelines.md`](../c4-av-guidelines.md).

## Sources and markers

- **[V]** verified at the cited source; **[I]** inferred, undocumented, or
  community evidence only. Every claim about Control4 cites its file. Snap
  One's text is paraphrased, never copied; only command, notification,
  capability, variable and XML names are spelled as the sources spell them.
- `PP`, `FUND`, `API`, `XML`: the DriverWorks references under
  `~/c4-tools/reference/`, in this order
  `docs-driverworks-proxyprotocol/source/includes/`,
  `docs-driverworks-fundamentals/source/includes/`,
  `docs-driverworks-api/source/includes/`,
  `docs-driverworks-xml/source/includes/`.
- `LIB`: Snap One's helper library `~/c4-tools/drivers-common-public/`, read
  for practice only.
- `TPL`: Snap One's public driver templates,
  <https://github.com/snap-one/drivers-template-code-public> at `50eee83`
  (2025-10-10), `proxies/avswitch_proxy/` and `modules/ramp_timer.lua`, read
  with `gh api`. They show which parameters Director actually puts in a
  command, where the proxy guide only lists them.
- `SDK-GH`: <https://github.com/snap-one/docs-driverworks> at `78d0c5b`
  (2026-12-01): `universal_minidrivers/um_driver.xml`,
  `sample_drivers/idc_controller/driver.lua` and `driver.xml`,
  `driver_development_training/Inter-driver Communication.md`.
- `C4DOC`: Control4's dealer help, pages under
  `https://docs.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/`:
  `room_connection_types.htm`, `get_room_connections.htm`,
  `examples_of_system_configurations.htm`,
  `verify_default_room_connections.htm`; and the *Composer Pro 2.10 Getting
  Started Guide* (revision S, room Properties pages 21 and 22).
- `PYATV`: pyatv 0.18.0 (MIT), read for behaviour:
  `pyatv/protocols/companion/api.py` (`HidCommand`, `hid_command`) and
  `pyatv/protocols/companion/__init__.py` (`MediaControlFlags`,
  `CompanionAudio`).
- `HW`: [`hardware-2026-12-04.md`](hardware-2026-12-04.md). `EC4`:
  [`edge-cases-control4.md`](../edge-cases-control4.md). `AVG`:
  [`c4-av-guidelines.md`](../c4-av-guidelines.md). `HOUSE`: the private
  handoff note's read-only look at the stock driver (its connection list),
  paraphrased here without ids.
- `HUE`: the owner's Hue project, `~/projects/c4-hue-driver`:
  `docs/syncbox-control4-research.md` (an `avswitch` device in this house's
  AV chain) and `src/hue_syncbox/syncbox/sources.lua` (`S:upstream`).
- `COMMUNITY`: pyControl4 `pyControl4/room.py` at `72428d2`; c4forums
  threads seen only as search summaries (the site refuses automated reads);
  third-party driver pages. Weak evidence; never the only basis for a
  design choice.

Placeholders, as in the rest of the repository: **9001** the stock Apple TV
driver, **9002** its `media_player` proxy, **9010** the companion, **9100**
the room. Invented for this note: **9011** a separate volume driver (option
C below), **9201**/**9202** the receiver's protocol driver and its
`receiver` proxy, **9301** another source (the Xbox), **9190** a scratch room.

## Short answer

1. **A room's volume goes to one device at a time, chosen by Director from
   the room's connections and the selected source's path.** The dealer sets
   end points and, optionally, Video Volume 1 and 2 and Audio Volume 1 and 2
   [V: C4DOC `room_connection_types.htm`]. Slot 1 has priority, and the
   end point in it manages volume only when it is on the selected AV path
   [V: C4DOC `get_room_connections.htm`]; Control4's own example has the TV
   manage volume for one source and the receiver for others, by path [V:
   C4DOC `examples_of_system_configurations.htm`]. That the Volume slots
   follow the same "first slot on the path" rule is [I]: Control4's example
   for the Volume slot is an AV switch in the path [V: C4DOC
   `room_connection_types.htm`], and owners report a source bound as the
   Audio Volume device getting volume only while it plays [COMMUNITY].
   Test VR2 settles it.
2. **If that rule holds, Control4 already does the per-source switch.** A
   device bound in a Volume slot that sits **only on the Apple TV's path**
   gets volume while the Apple TV is the source, and the receiver (the
   Video Audio End Point) gets it for every other source, with its slider,
   level and mute untouched. No driver logic picks the source.
3. **The cheapest candidate is the stock driver itself.** Its 7001 "Room
   Selection - Output" already offers `AUDIO_VOLUME` [HOUSE], and a source is
   always on its own path. If the stock driver turns `PULSE_VOL_UP` into a
   volume press on the box (not documented anywhere public [I]), B is one
   Composer binding and no code. Test VR1 first.
4. **Otherwise: a small `avswitch` driver in line** between the Apple TV's
   HDMI output and the receiver's input, bound in the room's Video Volume
   slot, that turns steps into Companion HID 8 and 9 through the companion.
   This is Control4's own documented example of a volume slot (an AV switch
   handling volume while another device stays the end point), and Snap One's
   own minidriver switcher puts a virtual `avswitch` in a source's path the
   same way [V: FUND `21_universal_minidrivers/_1-OVERVIEW.md`; SDK-GH
   `universal_minidrivers/um_driver.xml`].
5. **The proxy cannot be added to the companion later.** A proxy added,
   removed or changed in an update corrupts the projects that hold the
   driver [V: FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md`].
   The v1 contract's line "No proxy in v1. B adds one" must change: either B
   is a **separate driver** (recommended: v1 stays as it is, B installs as a
   new device, no capability change and so no controller reboot), or the
   companion declares the `avswitch` proxy, its connections and its final
   capabilities **before its first install anywhere**, dev builds included.
6. **Forwarding every source's volume through the companion to the
   receiver** (the handoff's first idea) is the fallback only if VR2 shows
   Director uses a Volume slot that is not on the path. It makes the
   companion a single point of failure for the room's volume and loses the
   receiver's level, slider and mute for every source (section 3); not
   recommended.

## 1. How a room picks its volume device

### 1.1 The room's connections

| Room connection | What it does | Source |
|---|---|---|
| Video End Point | Where the room's video ends (the TV by default) | [V] C4DOC `room_connection_types.htm` |
| Audio End Point 1 and 2 | Where Listen audio ends; a receiver added to the room takes the slot over from a TV | [V] same |
| Video Audio End Point (1 and 2) | Where the audio of a Watch source ends; the receiver overrides the TV | [V] same; the two priorities [V] C4DOC `get_room_connections.htm` |
| **Video Volume 1 and 2** | Gives volume management, while watching, to a device that is not the (video audio) end point; Control4's example is an AV switch while the TV stays the end point | [V] C4DOC `room_connection_types.htm` |
| **Audio Volume 1 and 2** | The same for Listen sources; the example is an audio switch | [V] same |

The binding itself: the room's consumer is shown in Composer as "Video
Volume 2 (RoomControl-AUDIO_VOLUME)", dragged onto a device's "Room
Selection - Output" [V: C4DOC `verify_default_room_connections.htm`]. A
device offers that provider as a type 7 (room) connection in the room range
7000 to 7999, carrying the class `AUDIO_VOLUME` [V: FUND
`11_connections/_1-OVERVIEW.md`; XML `15_common_xml/_34-connections.md`,
the TV example's 7000; PP
`116_proxy_and_protocol_best_practices/_2-AUTOBINDINGSANDTVDRIVERS.md`].
The room Properties pane's Audio Video Devices tab shows, per room, the end
points and "what is controlling the volume" [V: C4DOC Getting Started 2.10,
room Properties].

### 1.2 Which device gets volume

- **End points have priorities, and the path decides.** Composer puts the
  room's first end point in slot 1; that device manages volume when it is
  part of the selected AV path [V: C4DOC `get_room_connections.htm`].
  Control4's configuration example has the TV in Video Audio End Point 1
  managing volume for cable and the receiver in slot 2 managing it for the
  disc players [V: C4DOC `examples_of_system_configurations.htm`]: the end
  point on the selected source's path wins, in slot order.
- **A Volume slot overrides the end point** for the paths it is on: the
  documented AV-switch example only makes sense with both the switch and
  the TV on the path and the switch getting volume [V: C4DOC
  `room_connection_types.htm`, the example; I: the precedence].
- **A Volume-slot device that is not on the path** is [I]. Community
  reports (Sonos as the Audio Volume device, the receiver as end point):
  Sonos volume while Sonos plays, receiver volume for everything else
  [COMMUNITY: c4forums topic 38749 and topic 24648, search summaries only].
  That is the rule this note's recommendation rests on; **VR2** proves it
  in a scratch room before anything is built.
- **Per room, per kind:** the slots are set per room [V: C4DOC], and Watch
  uses the Video slots while Listen uses the Audio slots [V: same page,
  by the slots' definitions]. The source picks among them only through the
  path [I, as above].

### 1.3 The room's volume variables

The API lists the room's variables by position from 1000 [V: API
`36_variable/_12-ListofRoomVariables.md`]; Snap One's library names the same
ids [V: LIB `global/lib.lua`, `ROOM_VARS`]. pyControl4 reads
`CURRENT_VOLUME`, `IS_MUTED` and `POWER_STATE` by name [COMMUNITY]. Values
and formats beyond 1000 are [I] until VR0 reads them.

| Id | Name (library) | Meaning, as far as the sources go |
|---|---|---|
| 1000 | `CURRENT_SELECTED_DEVICE` | The selected source's proxy id, 0 when off (EC4 §1.2) |
| 1003 | `AUDIO_VOLUME_DEVICE` | The Audio Volume slot's device [I: by name] |
| 1004 | `VIDEO_VOLUME_DEVICE` | The Video Volume slot's device [I: by name] |
| 1009 | `CURRENT_VIDEO_AUDIO_PATH` | The audio part of the Watch path; a path variable's format is one `<id>` per device [V for 1007: LIB `global/msp.lua`, `OWVC.ParseRoomIdRoute`; I for 1009] |
| 1011 | `CURRENT_VOLUME` | The level the current volume device last reported; Control4's dealer help says programming on it needs a discrete-volume device [COMMUNITY: a search summary of C4DOC `example_using_room_variables.htm`] |
| 1015 | `CURRENT_VOLUME_DEVICE_ID` (API: `Variable_Current_Volume_Device`) | **The device the room sends volume to right now** [I: by name]; the cheapest proof of routing |
| 1016, 1017 | `HAS_DISCRETE_VOLUME`, `HAS_DISCRETE_MUTE` | The current volume device's capabilities, which decide slider or buttons [I] |
| 1018 | `IS_MUTED` | From the current volume device's `MUTE_CHANGED` [I] |
| 1020 to 1022 | `USE_DEFAULT_VOLUMES`, `DEFAULT_AUDIO_VOLUME`, `DEFAULT_VIDEO_VOLUME` | The room's "Enable Default Volume" levels [V: C4DOC Getting Started, room Miscellaneous view; I: ids] |
| 1023, 1025, 1024 | `VOLUME_IS_LINKED`, `MUTE_IS_LINKED`, `LINKED_ROOM_LIST` | Linked-room volume and mute (pitfall P6) |
| 1035 | `SCENE_IS_DISCRETE_VOLUME` | A media scene sets a level (pitfall P3) [I] |

### 1.4 What the room sends to its volume device

| Command | Parameters | Who sends it | Source |
|---|---|---|---|
| `PULSE_VOL_UP`, `PULSE_VOL_DOWN` | `OUTPUT` (the device's output binding) | A tap on a remote or Navigator button; programming | Names [V: PP `8_audio_video_switch_proxy_commands/_37-PULSEVOLUP.md`, `_36-PULSEVOLDOWN.md`; PP `21_receiver_proxy_commands/_37`, `_36`]; `OUTPUT` as Director fills it [V: TPL `avswitch_device_class.lua`, `PrxPulseVolumeUp`]; who sends which [I] |
| `START_VOL_UP` … `STOP_VOL_UP`, `START_VOL_DOWN` … `STOP_VOL_DOWN` | `OUTPUT` | A held button (Halo, SR-260, touch screens) [I] | [V: PP 8/`_61-STARTVOLUP.md`, `_60-STARTVOLDOWN.md`, `69-STOPVOLUP.md`, `_68-STOPVOLDOWN.md`]; Snap One's template turns a start into a repeat every 100 ms with a failsafe of 60 repeats [V: TPL `modules/ramp_timer.lua`, `DEFAULT_INTERVAL`, `DEFAULT_MAX_COUNT`; `avswitch_device_class.lua`, `StartVolumeUp`] |
| `SET_VOLUME_LEVEL` | `LEVEL`, `OUTPUT` | The OS 3 Navigator slider, sampled every `throttled_vol_ms_rate` (750 ms by default); default volumes, media scenes, programming [I for the last three] | [V: PP 8/`_53-SETVOLUMELEVEL.md`; PP `116…/_4-OS3NAVIGATORUIANDVOLUMECONTROL.md`; TPL `PrxSetVolumeLevel` reads `LEVEL`] |
| `MUTE_ON`, `MUTE_OFF`, `MUTE_TOGGLE` | `OUTPUT` | Mute buttons, programming | [V: PP 8/`_15-MUTEON.md`, `_14-MUTEOFF.md`, `_16-MUTETOGGLE.md`] |
| `ON`, `OFF`, `SET_INPUT`, `CONNECT_OUTPUT`, `DISCONNECT_OUTPUT` | `INPUT`, `OUTPUT`, `AUDIO`, `VIDEO`, `PREV_DEV_LIST` (3.4.2+) | Pathing, to every switch on the path, whether or not it handles volume | [V: PP 8/`_28-ON.md`, `_27-OFF.md`, `_46-SETINPUT.md`, `_3-CONNECTOUTPUT.md`, `_5-DISCONNECTOUTPUT.md`; HUE `syncbox-control4-research.md` §1.3 from TPL] |

A room also accepts these volume commands **from a driver or Director's
API** (`C4:SendToDevice(room, "PULSE_VOL_UP", {})`, `SET_VOLUME_LEVEL
{LEVEL}`, `MUTE_TOGGLE`) and passes them to its current volume device
[COMMUNITY: pyControl4 `room.py` sends exactly these to rooms]. That is how
VR2 can drive a scratch room without a person. A command the room does not
know is passed to the selected source [V: API
`19_media_management_miscellaneous/_2-Room_Keypress_Commands_from_Receiver_Driver.md`],
whose example output also shows a `ROOM_ID` parameter on commands the room
forwards; whether volume commands carry `ROOM_ID` is [I] (VR2 logs it).

### 1.5 What the room expects back

- `VOLUME_LEVEL_CHANGED {LEVEL, OUTPUT}` and `MUTE_CHANGED {MUTE, OUTPUT}`,
  sent by the protocol driver to its proxy [V: PP
  `7_audio_video_switch_protocol_notifications/_10-VOLUMELEVELCHANGED.md`,
  `_6-MUTECHANGED.md`; PP `20_receiver_protocol_notifications/_10`, `_6`;
  TPL `avswitch_proxy_notifies.lua`]. `C4:SendToProxy` sends a notify on a
  binding of 1000 or more [V: API `25_proxy/_6-SendToProxy.md`].
- The room's level and mute icon (1011, 1018) follow these [I]. AV drivers
  answer what they were asked; Director ignores unsolicited AV notifications
  [V: PP `116…/_1-AVPATHINGUNSOLICITEDNOTIFICATIONSANDCONTROL4UI.md`].
- A device that reports nothing leaves the level unknown. With
  `has_discrete_volume_control` false the room has nothing to put on a
  slider, and the Navigator shows up and down buttons instead [I: by
  1016's role; VR9 confirms on the owner's app and Halo].
- **The Apple TV reports neither.** HID 8 and 9 moved the receiver one step
  each and the box answered nothing; pyatv timed out waiting [V: HW]. pyatv
  waits for an `_iMC` event whose `_mcF` has the `Volume` flag (0x0100), set
  only when the box itself controls a level (HomePods, AirPlay speakers),
  and only then are `GetVolume` and `SetVolume` with `_vol` usable [V:
  PYATV `CompanionAudio`, `MediaControlFlags`]. There is no mute among the
  Companion HID codes [V: PYATV `HidCommand`, 1 to 19]. So: **steps only;
  no level, no mute, no feedback** in this house.

## 2. What a driver needs to sit in a Volume slot

### 2.1 Who can be bound there

Any device whose proxy offers a provider room connection with
`AUDIO_VOLUME`: TVs and receivers (their 7000 "Room Selection - Output")
[V: PP `116…/_2`; XML `15_common_xml/_34-connections.md`], AV switches [V:
C4DOC], and the stock Apple TV (its 7001 carries `AUDIO_SELECTION` and
`AUDIO_VOLUME`) [HOUSE]. The room sends the commands of 1.4 to that proxy,
which hands them to its protocol driver in `ReceivedFromProxy` [V: API
`25_proxy/_5-ReceivedFromProxy.md`].

### 2.2 Proxy choices

| Proxy | Fits? | Why |
|---|---|---|
| **`avswitch`** | **Yes** | Has the whole volume command set and capabilities [V: PP 8/, PP `6_audio_video_switch_capabilities/`]; can sit in the path with one input and one output; Control4's own example of a Volume-slot device; Snap One's minidriver switcher is a virtual `avswitch` in a source's path [V: FUND 21/_1; SDK-GH `um_driver.xml`, an extra `avswitch` proxy with an `AVSWITCH` proxy connection]; the owner's Hue sync box driver is one in this house's chain [HUE] |
| `receiver` | Possible | Same volume set [V: PP 19/, 21/]; but a receiver is expected to be an end point and has tuner, surround and auto-binding baggage (7000) that do not fit a pass-through |
| `amplifier` | No | Audio only [V: PP `4.5_amplifier_proxy_capabilities/`]; cannot carry the Apple TV's video path |
| Combo driver, no proxy (v1 as it is) | **No** | A combo driver has no proxy and shows its UI only in Composer [V: FUND `5_important_concepts_and_terminology/_2.5-COMBODRIVER.md`]; whether a room would send volume to a proxy-less device, and how it would read its capabilities, is undocumented [I]; and such a device cannot be in an AV path, so by 1.2 it would never be chosen |
| `media_player` | Only the stock one | The source's own slot (option 0 below); we do not replace the stock driver |

AV and room bindings cannot be created at run time
(`C4:AddDynamicBinding` does not cover them) [V: API
`22_miscellaneous/_1-AddDynamicBinding.md`], so every connection is static
in `driver.xml`. Non-binding connections (a path without a cable) need OS
4.1.0 [V: FUND `11_connections/_4-NONBINDINGCONNECTION.md`], so they are not
available on the house's 3.4.3.

### 2.3 Connections (for the `avswitch` driver)

| Id | Type | Name | Consumer | Class | Why |
|---|---|---|---|---|---|
| 5001 | 2 proxy | Apple TV Volume | False | `AVSWITCH` | The proxy binding [V: SDK-GH `um_driver.xml`; FUND `11_connections/_6-PROXYBINDINGSINGLE.md`] |
| 1000 | 5 video | From Apple TV | True | `HDMI` | The Apple TV's HDMI output binds here |
| 2000 | 5 video | To Receiver | False | `HDMI` | Binds to the receiver input the Apple TV is plugged into |
| 3000 | 6 audio | From Apple TV | True | `HDMI` | The same cable's audio, so a "video with audio" path exists through the device [HUE `syncbox-control4-research.md` §1.2] |
| 4000 | 6 audio | To Receiver | False | `HDMI` | An AV switch's audio outputs must start at 4000 or its proxy events misfire [V: PP `8.7_avswitch_proxy_events/_0-HEADER.md`] |
| 7001 | 7 room | Room Selection - Output | False | `AUDIO_VOLUME` only | The Volume-slot provider. **Not** `VIDEO_SELECTION`/`AUDIO_SELECTION` (it must never become an end point) and **not** id 7000, which Composer auto-binds for receivers and TVs [V: PP `116…/_2`]; 7001 keeps the binding a deliberate dealer step, as the stock Apple TV's own 7001 is [I: that a non-7000 id is never auto-bound] |
| 1 (option C only) | 1 control | Apple TV Companion | True | a private class, e.g. `ATV_COMPANION` | Finds the companion, as Snap One's inter-driver sample does [V: SDK-GH `idc_client/driver.xml`, `idc_controller/driver.lua`] |

Every AV and room connection carries `proxybindingid="5001"` [V: XML
15/_34]. Whether the stock driver's 2001 "HDMI Out" is a video-only or an
audio/video connection decides whether 1000 alone or 1000 plus 3000 must
take it (VR0 reads its type and classes).

### 2.4 Capabilities

| Capability | Value | Why |
|---|---|---|
| `has_up_down_volume_control` | True | Steps reach the receiver [V: HW; PP 6/`_18-HASUPDOWNVOLUMECONTROL.md`] |
| `has_discrete_volume_control` | False | No level can be set or read here (1.5) [V: PP 6/`_12`] |
| `has_toggle_mute_control`, `has_discrete_mute_control` | False, unless the owner picks mute through the receiver (Q2 below) | No mute in Companion HID (1.5) [V: PP 6/`_14`, `_10`] |
| every bass, treble, balance, loudness capability | False | [V: PP 6/] |
| `video_consumer_count`, `video_provider_count`, `audio_consumer_count`, `audio_provider_count` | 1, 1, 1, 1 | Must match the connections [V: PP 6/`_21`, `_22`, `_1`, `_2`] |
| `can_switch_separately`, `requires_separate_switching`, `can_upclass`, `can_downclass` | False | A pass-through [V: PP 6/`_4`, `_20`, `_5`, `_3`] |
| `throttled_vol_ms_rate` | not set | It paces the slider [V: PP `116…/_4`]; with no discrete volume there is no slider [I] |

Capabilities are static for these proxies: a runtime
`DYNAMIC_CAPABILITIES_CHANGED` is documented only for `light_v2` and the
camera [V: PP `63_light_v2_capabilities/_13.6-HASEXTRAS.md`; PP
`38_camera_protocol_notification/_2.7-DYNAMICCAPABILITYCHANGED.md`]; a
driver reads its own with `C4:GetCapability` [V: API
`22_miscellaneous/_7-GetCapability.md`].

### 2.5 Adding it later

| Change on an installed device | Allowed? | Source |
|---|---|---|
| Add, remove or change a `<proxy>` | **No: a new driver is required**; the proxy is created only when the device is added | [V] FUND 14/_2 |
| Add a connection | Yes (only add, never remove or retype) | [V] FUND 14/_2 |
| Change `<capabilities>` | Works only after a controller reboot from System Manager on this house | [V: AVG §4.1 item 7, the owner's projects; the docs are silent] |

So the companion as it stands (combo, self-proxy, no capabilities) can
**never** become the Volume-slot device by an update. B as a **separate
driver** is a new device: no proxy change, no capability change, no reboot,
and v1 can ship today. The companion only gains, in a later update, an
optional control connection (allowed) and a device command for the volume
driver (Lua only).

## 3. Passing volume on to the receiver (the forwarding design)

This is what the companion would have to do if it were the room's volume
device for every source, which is only possible if VR2 shows Director uses
a Volume-slot device that is not on the path.

- **Sending:** `C4:SendToDevice(9202, "PULSE_VOL_UP", {OUTPUT = <the
  receiver's output id>})`, and the same for `SET_VOLUME_LEVEL {LEVEL}` and
  `MUTE_*`. `SendToDevice` sends a command message to any device id [V: API
  `32_serial_network_device/_19-SendToDevice.md`, whose example drives a
  light this way]; that a receiver proxy accepts its own commands this way
  from another driver is [I] (it is what Composer programming does);
  `SendToProxy` reaches only proxies bound to our own bindings [V: API
  25/_6], so it cannot. The `OUTPUT` value the receiver expects is the one
  Director would send (VR2 logs it); a wrong one can move the wrong zone.
- **Mirroring:** the receiver's `VOLUME_LEVEL_CHANGED` and `MUTE_CHANGED`
  go to its own proxy; no documented call lets another driver receive them.
  Its proxy's variables could be watched with `C4:RegisterVariableListener`
  if the receiver proxy exposes level and mute as variables, which is
  undocumented [I] (VR0 lists them with `C4:GetDeviceVariables`, API
  `22_miscellaneous/_12-GetDeviceVariables.md`). The room's 1011 and 1018
  would follow the companion itself, so watching them is circular.
- **Capabilities do not fit both routes.** The receiver wants the slider
  (`has_discrete_volume_control` true); the Apple TV cannot honour a level.
  One static set has to lie for one of them (2.4).
- **Verdict:** every source's volume would pass through our driver: if it
  stops, the room has no volume at all; the receiver's slider, level and
  mute icon degrade for every source; and G23 ("volume for other sources goes
  where it went before") is met only in letter. Use it only if VR2 rules
  out the path design, and then ask the owner whether B is still worth it.

## 4. Following the source

- **With the path rule (options 0 and A/C):** Director re-picks the volume
  device at every selection, at once, from the path it builds [I, 1.2]. The
  driver does nothing to switch. It can **verify** it: room variable 1015
  should be its proxy id while 1000 is the Apple TV (9002) and something
  else otherwise; a mismatch goes to Status and Last Action.
- **Without it (section 3):** route at command time. Keep 1000 from the
  listener the room logic already has (`C4:RegisterVariableListener`, first
  callback at once [V: API `36_variable/_10-RegisterVariableListener.md`]),
  and re-read it with `C4:GetDeviceVariable(room, 1000)` [V: API
  `36_variable/_5-GetDeviceVariable.md`] when a command arrives, so a source
  change a moment earlier is never missed. Apple TV if it equals the stock
  proxy (9002), the receiver otherwise; 0 (off) drops the command. A
  universal-minidriver "app" source playing on the Apple TV has its own
  proxy id in 1000 [V: FUND 21/_1 describes the switcher taking over as the
  selected device] and would be missed (P8); the path rule has no such gap.
- **Listen:** an Apple TV picked under Listen uses the Audio Volume slots
  (1.1); bind the volume device there too if B should apply to Listen.

## 5. Pitfalls

| # | Pitfall | What to do |
|---|---|---|
| P1 | **Ramps run away.** A lost or late `STOP_VOL_*` leaves volume climbing; Snap One's keypad guide warns that a short press can look like a long hold when Director is busy [V: PP `62_keypad_button_link_bindings/_1-KEYPADBUTTONLINKBINDINGS.md`, `DO_RELEASE`], and Snap One's own template caps a ramp at 60 repeats [V: TPL `ramp_timer.lua`] | A ramp is paced press-and-release steps, never a held HID press; it stops at its `STOP`, at any other volume command, at `OFF`/`DISCONNECT_OUTPUT`, at the box going asleep or the session dropping, and at a hard cap (proposed 20 steps or 6 s, whichever first). G22 |
| P2 | **Step rate.** The box answers nothing, so nothing paces the queue; too fast loses steps at the receiver (CEC is slow), too slow feels dead | Pace from VR5's measurement; at most one step queued; never replay steps after a reconnect |
| P3 | **Discrete level requests** arrive anyway: the room's default volume at room on (1020 to 1022), a media scene with a level (1035), programming's Set Volume, a slider on a device that ignores capabilities [I] | Ignore and log `SET_VOLUME_LEVEL`; **never** turn a level into a burst of steps (the current level is unknown). Tell the dealer that default volumes and scene levels do not apply while the Apple TV is the source |
| P4 | **Mute** is not in Companion HID | No mute (capabilities false), or forward mute to the receiver proxy (Q2); never claim a state |
| P5 | **No feedback:** 1011 and 1018 go stale while the Apple TV is the source; the Navigator shows buttons, not a level | Never send `VOLUME_LEVEL_CHANGED`/`MUTE_CHANGED` from guesses (G20; PP `116…/_1`) |
| P6 | **Linked rooms** (1023, 1025, 1024): a step in one room is passed to the linked rooms' volume devices [I]; two rooms on the same Apple TV through one shared in-line device could double each step | VR0 reads whether the house links any room; the manual says linked volume with the Apple TV room is untested; no de-duplication guesswork in v1 of B |
| P7 | **Two candidates on the same path:** the stock 7001 also offers `AUDIO_VOLUME`; bound in slot 1 with ours in slot 2, slot 1 wins [I: the slot priority of 1.2] | Bind exactly one; the companion's Status warns if 1015 names the stock proxy while the volume driver is installed |
| P8 | **App sources** (universal minidrivers) put another id in 1000 | Path rule handles it if their path runs through the in-line device; forwarding (section 3) would miss them; VR0 reads 1000 when an Apple TV app tile is picked |
| P9 | **Box asleep or session down** | Drop the step and log it; never let a volume press wake the box (it would look like a person's wake to the room logic, C3 of EC4); VR7 checks whether HID 8 or 9 wakes a sleeping box |
| P10 | **The box's own route to the receiver.** HW shows steps arrive with "Control TVs and Receivers" off, but the mechanism (HDMI-CEC volume or otherwise) is T1's; the box has no IR transmitter, so in "via IR" mode network steps go nowhere, silently [I: the handoff's Apple sources]. If it is CEC, B rests on CEC against the owner's rule (G24) | T1 (VR8) reads the Volume Control mode; a CEC route is an owner's departure in AVG §7. Installation check for dealers: the iPhone's Control Center remote changes the volume (it goes through the box) |
| P11 | **In-line placement side effects:** deleting the volume driver without rebinding drops the Apple TV from the room's sources; Director sends it `ON`, `SET_INPUT` and `OFF` that it must answer at once with `ON`, `INPUT_OUTPUT_CHANGED` and `OFF` [V: PP 7/`_4`, `_7`, `_8`]; a Hue sync box driver downstream of the receiver walks one level of bindings above the receiver [HUE `sources.lua`, `S:upstream`] and would see "Apple TV Volume" instead of the Apple TV | Document removal as "rebind the Apple TV to the receiver first"; the Hue driver's upstream walk is the owner's other project (flag only) |
| P12 | **Proxy and capabilities fixed at first install** (2.5) | Separate driver, or decide before the companion's first install |
| P13 | **Auto-binding:** id 7000 is auto-bound for receivers and TVs [V: PP `116…/_2`] | Use 7001 (2.3) |
| P14 | **Two companions or two volume drivers on one box** | Each volume device acts only for its own path; EC4 L13's duplicate rule extends to the volume driver |
| P15 | **Remote access and Halo voice** | Same room commands [I]; nothing special |
| P16 | **HomePod or AirPlay-speaker setups** (another dealer's house): the box then reports a level and accepts `SetVolume` [V: PYATV `CompanionAudio`] | A later variant could claim discrete volume and report the level; capabilities are static, so that is a separate driver file decided later, never a runtime switch |

## 6. Recommended design

**Step 0, no code: try the stock driver (VR1).** If the stock driver moves
the receiver when its proxy gets `PULSE_VOL_UP`, B is a Composer binding:
the room's free Video Volume slot to the stock Apple TV's 7001. Director
then sends volume to the stock driver only while the Apple TV is the source
(it is always on its own path) and to the receiver otherwise. The companion
keeps no proxy; B's contract becomes a page in the manual plus VR2's proof.

**Otherwise, option C (recommended): a separate "Apple TV Volume" driver**
(`src/appletv_volume/`, a second package; `tools/build.sh` already builds
one per `src/*/driver.xml`):

- Proxy `avswitch`, the connections of 2.3, the capabilities of 2.4, all
  fixed in its first release.
- The dealer puts it **in line** (Apple TV HDMI out → its input; its output
  → the receiver input the Apple TV used) and binds the room's Video Volume
  slot (and Audio Volume, if the Apple TV is a Listen source) to its 7001.
- It binds to the companion over a control connection and sends each step
  as a device command (`C4:SendToDevice(9010, "VOLUME_STEP", {DIRECTION =
  "UP"})`, received in the companion's `ExecuteCommand`), the documented
  inter-driver pattern [V: SDK-GH `idc_controller/driver.lua`, `EC.API_COMMAND`
  for a command sent with `SendToDevice` and `RFP.API_COMMAND` for one sent
  over a binding]. The companion puts it on its one Companion queue with
  wake and sleep (G2) as HID 8 or 9, press then release, and drops it when
  the box is not awake or the session is down (P9).
- Behaviour: `PULSE_VOL_*` → one step; `START_VOL_*` → paced steps under
  P1's caps; `SET_VOLUME_LEVEL` → logged, ignored (P3); `MUTE_*` → per Q2;
  pathing commands answered at once (P11); no level or mute notifications
  (P5); Status names what 1015 says (section 4).
- Why separate: v1 ships as it is (no proxy, no capabilities); B is optional
  per installation; adding it needs no controller reboot and never a
  re-add of the companion (its pairing survives); if B is dropped, nothing
  of it remains in the companion.

**Option A, the same thing inside the companion**, only if the owner wants
one package: the companion then declares `<proxy
proxybindingid="5001">avswitch</proxy>` instead of the combo self-proxy,
with 2.3 and 2.4, **before its first install anywhere**. Bonus: Director's
`ON`/`SET_INPUT` on the in-line device is a documented signal that Control4
just routed the Apple TV (useful for EC4 C2 and C3). Cost: the decision is
made before VR2 has proved the path rule, and a dropped B leaves an idle AV
switch in every project forever.

**Option B, forwarding (section 3):** only if VR2 shows the path rule is
false, and then as an owner's decision with its costs stated.

**Control4 guidelines** (AVG rows): G17 the dealer binds the slot; G18 the
command set handled as above; G19 up and down only; G20 nothing reported
that the box did not report; G21 not applicable without a slider; G22 P1;
G23 met by Director's own path rule, not by our forwarding; G24 open until
T1 (VR8); G25 and G26 the ids of 2.3, with 7001 chosen over 7000 on purpose
(written down as a reasoned choice, not a departure: G26's auto-binding is
for end-point devices); G1 and G30 kept by putting the proxy in a new
driver.

## 7. Live tests

One step at a time; anything in the house room only when the owner says it
is free, restoring what was found; scratch-room steps need neither the owner
nor the Apple TV. None waits more than a minute.

| # | Question | How | Needs |
|---|---|---|---|
| VR0 | The house's starting point: room variables 1000, 1003, 1004, 1009, 1011, 1015 to 1018, 1020 to 1025, 1035 at Watch Apple TV, Watch another source, an Apple TV app tile, Listen, Off; the receiver proxy's variables (`GetDeviceVariables`); the stock driver's 2001 type and classes and the room's slot bindings | Probe logs (read only) while the owner picks sources; the Windows session reads Composer's connections | Owner picks sources; changes nothing |
| VR1 | Does the stock driver act on volume? | Probe sends `PULSE_VOL_UP`, then `PULSE_VOL_DOWN`, to 9002 while the Apple TV is the source; the owner watches the receiver. If it steps: the Windows session binds the free Video Volume slot to the stock 7001; owner presses volume on the app with the Apple TV, then with another source; 1015 logged; unbind unless adopted | Room free, owner's eyes |
| VR2 | **The path rule.** Is a Volume-slot device used only while it is on the selected path, and does it beat the end point? | Scratch room 9190: a generic receiver as Video Audio End Point, two generic sources, a probe `avswitch` with 2.3's connections; (a) probe in line for source 1 only, (b) probe bound in the slot but in no path. The probe selects each source (`SELECT_VIDEO_DEVICE`), sends `PULSE_VOL_UP` to the room and logs who receives it, plus 1015 | Scratch only |
| VR3 | What the room sends an up-and-down-only device: for `SET_VOLUME_LEVEL`, for `START`/`STOP`, for `MUTE_TOGGLE` with mute capabilities false; and 1016, 1017 | Part of VR2: the probe sends each to the room and logs | Scratch only |
| VR4 | The parameters Director fills (`OUTPUT`, `ROOM_ID`) and the order of pathing commands to an in-line device | Part of VR2 | Scratch only |
| VR5 | Step pacing: how fast can steps go and all land? | VM prototype: 10 steps at 400, 250 and 150 ms; owner reads the receiver's level before and after, and the level is put back | Room free, owner's eyes |
| VR6 | Optional, informative only: does a held HID volume press repeat by itself? | Prototype press, release after 1 s, at low volume | Owner at the receiver |
| VR7 | Does HID 8 or 9 wake a sleeping box? | Prototype, box asleep, one step | Owner's eyes |
| VR8 | T1: the box's Volume Control mode (CEC, IR, Auto) | Owner reads Settings | Owner |
| VR9 | With the volume driver installed (dev build): what Halo, the app and a touch screen send for tap and hold, their cadence, and that another source still gets the receiver's slider | Driver log; owner presses, one ask at a time | Room free |

VR0, VR2 to VR4 decide the design; VR1 may make it unnecessary; VR5 sets
the ramp; VR8 decides whether B is an owner's departure on CEC.

## 8. Questions for the owner

- **Q1** If the stock driver does not do it (VR1): one package (option A,
  decided before the companion's first install) or a separate volume driver
  (option C, recommended)?
- **Q2** Mute while the Apple TV is the source: none (honest, the box has
  none), or forwarded to the receiver's proxy (needs a receiver picker and
  VR2's `OUTPUT` value; the mute icon stays unknown)?
- **Q3** If T1 shows the box reaches the receiver over HDMI-CEC volume: keep
  B as a written departure from "nothing relies on CEC", or drop it?
- **Q4** In-line placement changes the Apple TV's bindings (P11): accepted?
- **Q5** What B should gain over the receiver's own Control4 volume: with a
  two-way receiver driver, the Apple TV route gives up the slider, the level
  and the mute state while the Apple TV plays. Is the goal one-press parity
  with the Siri Remote, or something the receiver's driver cannot do?

## Sources

Local (read 2026-12-04): the PP, FUND, API and XML files named in each row;
`~/c4-tools/drivers-common-public/global/lib.lua`, `global/msp.lua`; pyatv
0.18.0 (this project's read-only reference copy); this repository's
[`design.md`](../design.md), [`v1-design.md`](../v1-design.md),
[`edge-cases-control4.md`](../edge-cases-control4.md),
[`c4-av-guidelines.md`](../c4-av-guidelines.md),
[`hardware-2026-12-04.md`](hardware-2026-12-04.md),
[`companion-protocol.md`](companion-protocol.md) and the private handoff
note; the Hue project's `docs/syncbox-control4-research.md` and
`src/hue_syncbox/syncbox/sources.lua`.

Web (read 2026-12-04):

- Control4 dealer help: room connection types, get room connections,
  examples of system configurations, verify default room connections:
  <https://docs.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/room_connection_types.htm>,
  <https://docs.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/get_room_connections.htm>,
  <https://docs.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/examples_of_system_configurations.htm>,
  <https://docs.control4.com/help/c4/software/cpro/dealer-composer-help/content/composerpro_userguide/verify_default_room_connections.htm>
- Control4, *Composer Pro 2.10 Getting Started Guide*, revision S:
  <https://docs.control4.com/docs/product/composer-pro/dealer-getting-started/english/revision/S/composer-pro-getting-started-rev-s.pdf>
- Control4, *Apple TV Driver Quick Start Guide* (2021; says nothing about
  volume):
  <https://docs.control4.com/docs/product/apple-tv-driver/dealer-quick-start-guide/english/latest>
- Snap One, `snap-one/drivers-template-code-public` (`50eee83`) and
  `snap-one/docs-driverworks` (`78d0c5b`), read with `gh api`.
- pyControl4, `pyControl4/room.py` (`72428d2`):
  <https://github.com/lawtancool/pyControl4>
- c4forums topics 38749 ("Audio end point 2 volume usage") and 24648
  ("Volume Control & Set Volume"), search summaries only.
- Third-party Apple TV driver pages (none documents the stock driver's
  volume handling): <https://drivercentral.io/platforms/control4-drivers/audio-video/apple-tv/>,
  <https://www.ixome.ai/community/article/66>
