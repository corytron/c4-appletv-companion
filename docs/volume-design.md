# Contract: the Apple TV Volume driver (#13, option C)

**Contract**, 2026-12-08. It is built against
[`research/volume-routing.md`](research/volume-routing.md), whose tables are
cited here by section rather than repeated. The owner's decisions were made
on 2026-12-08, when the feature was reopened as a measured run (see "How this
is built"):

| # | Question (research §8) | Decision |
|---|---|---|
| Q1 | One package or a separate driver | **Separate driver (option C).** The companion is installed, and a proxy cannot be added to an installed driver (research §2.5). |
| Q2 | Mute while the Apple TV is the source | **None in the first cut.** Companion HID has no mute code: pyatv's `HidCommand` stops at 19. The Siri Remote's mute works over CEC, so a probe for an undocumented code is optional test VR10. |
| Q3 | If the box reaches the receiver over HDMI-CEC | **Go ahead.** This is a written departure from "nothing relies on CEC" (see "Control4 guidelines"). |
| Q4 | In-line placement changes the Apple TV's bindings | **Accepted.** The manual says how to remove the driver. |
| Q5 | What B gains | **Mainly a test run.** It is installed on the house only if it turns out better than the receiver's own volume. |

## What it is

A second package, `appletv_volume.c4z`, built from `src/appletv_volume/` by
the existing `tools/build.sh`, which builds one package for each
`src/*/driver.xml`.
- **Its own proxy:** `avswitch`, with research §2.3's connections and §2.4's
  capabilities. All of them are fixed in its first release, dev builds
  included.
- **Where it sits:** the dealer places it in line, from the Apple TV's HDMI
  output to the receiver input the Apple TV used. The room's Video Volume
  slot (and Audio Volume, if the Apple TV is a Listen source) is bound to
  its 7001.
- **How it reaches the box:** it binds to the companion over control
  connection 1, class `ATV_COMPANION`, and sends each volume step there.

The companion gains one provider connection and one command, and nothing
else:

```xml
<connection>
	<id>1</id>
	<type>1</type>
	<connectionname>Apple TV Volume</connectionname>
	<consumer>False</consumer>
	<classes><class><classname>ATV_COMPANION</classname></class></classes>
</connection>
```

Adding a connection is allowed on an installed device (research §2.5). The
companion's proxy and capabilities do not change, so no controller reboot
is needed.

## The wire between the two drivers

```
volume driver  C4:SendToProxy(1, "VOLUME_STEP", { DIRECTION = "UP" | "DOWN" })
companion      ReceivedFromProxy(1, "VOLUME_STEP", params)  ->  dispatch.binding(1).VOLUME_STEP
```

[V: API `25_proxy/_6-SendToProxy.md`] A binding id below 1000 is sent as a
command, and the page's own example sends to a contact binding (11). The
bound driver receives it in `ReceivedFromProxy`, as research §6 cites for
Snap One's inter-driver sample.

**Companion side** (`atv/app.lua`, new `A:volume_step(direction)`):
- It sends one press, `link.session:volume_up()` or `volume_down()`
  (`atv/companion.lua`, HID 8 or 9 as press then release), and only when
  `link.ready` is true and `link.class == "on"`.
- Otherwise it drops the step and logs it at debug level: **a volume press
  never wakes the box** (research P9).
- Steps are not room actions, so they do not count toward the command cap
  (#52).
- Any other `DIRECTION` value is logged and dropped.

## The volume driver's behaviour

Proxy commands arrive on binding 5001 (research §1.4).

| Command | Behaviour |
|---|---|
| `PULSE_VOL_UP`, `PULSE_VOL_DOWN` | One step. |
| `START_VOL_UP`, `START_VOL_DOWN` | Steps every `STEP_MS` until the matching `STOP_VOL_*` arrives. A new `START` in the other direction replaces the ramp. |
| `STOP_VOL_UP`, `STOP_VOL_DOWN` | Ends the ramp. A `STOP` with no ramp running is ignored. |
| Ramp caps (P1) | A ramp ends by itself after `RAMP_MAX_STEPS` steps or `RAMP_MAX_MS`, whichever comes first, so a lost `STOP` cannot run the volume away. |
| `SET_VOLUME_LEVEL` | Logged and ignored (P3). |
| `MUTE_ON`, `MUTE_OFF`, `MUTE_TOGGLE` | Logged and ignored (Q2). |
| `ON`, `OFF`, `SET_INPUT`, `CONNECT_OUTPUT`, `DISCONNECT_OUTPUT` and other pathing commands | Accepted at once with no action (P11). |
| Notifications | None: the box reports neither a level nor a mute (P5). |

**Starting values:**
- `STEP_MS` = 250, until live test VR5 measures how fast steps can go and
  all land.
- `RAMP_MAX_STEPS` = 20 and `RAMP_MAX_MS` = 6000.
- **Pacing (P2):** steps from any source, pulse or ramp, leave at most one
  per `STEP_MS`. A pulse that arrives sooner waits its turn. At most
  `QUEUE_MAX` = 5 steps wait; more are dropped.

**Properties:**
- `Status` (read-only): "Bound to the Apple TV Companion" or "Not bound: bind
  connection 1 to the companion", then the last step and its time.
- `Debug Mode`, as the companion's.

There are no actions.

**Not bound:** steps are dropped, and the Status says why.

## Modules

| File | What | Who writes it |
|---|---|---|
| `src/appletv_volume/vol/ramp.lua` | A pure state machine: pulses, starts, stops and timer ticks in, "send a step now" and "arm the timer for N ms" out; pacing, queue and caps. No C4 calls; time and timers are injected. | Drafted by houtini-lm-mac from this contract, then reviewed and finished by Claude |
| `tests/spec/ramp_spec.lua` | busted spec for `ramp.lua` | Drafted by houtini-lm-mac, finished by Claude |
| `src/appletv_volume/driver.lua` | DriverWorks glue: `common/dispatch` (`dispatch.binding(5001)` for the proxy), `common/log`, timers, `C4:SendToProxy(1, …)`, the Status property | Claude |
| `src/appletv_volume/driver.xml` | Proxy `avswitch`, connections and capabilities (research §2.3, §2.4), properties, icons | Claude |
| `src/appletv_companion/atv/app.lua`, `driver.lua`, `driver.xml` | `A:volume_step`, `dispatch.binding(1).VOLUME_STEP`, connection 1 | Claude |
| `tests/spec/volume_driver_spec.lua`, additions to `app_spec.lua` | Glue specs with the fake C4 | Claude, stubs from houtini-lm-mac |

## GPU work (owner's GPU-first rule)

- **`rampsim`, a new `gpu_toolkit` tool:** a Monte Carlo of `ramp.lua`'s
  rules on the GPU, run over millions of random command streams. The streams
  include lost and late `STOP`s, interleaved pulses, direction flips and
  jittered timers. Its invariants:
  - no step after a `STOP` beyond the step already due;
  - never more than `RAMP_MAX_STEPS` steps per ramp;
  - no two steps closer than `STEP_MS`;
  - the queue never above `QUEUE_MAX`.

  Differential check: a sample of the streams is also run through the real
  `ramp.lua`, and the two must agree step for step. It is added to
  `tools/check.sh` as `gpu-rampsim`, with exit 77 skipping where there is
  no GPU, as the other GPU checks do.
- **Icons:** `gpu_toolkit.render` and `imgdiff`, in the companion's style
  (#34).
- **Hardware rounds:** Composer is read with `ocr-remote`.

## Control4 guidelines

These are the AVG rows of `docs/c4-av-guidelines.md`, met as research §6
lists them:
- **G17:** the dealer binds the slot.
- **G18:** the command set is handled as in the table above.
- **G19:** volume up and down only.
- **G20:** nothing is reported that the box did not report.
- **G21:** does not apply, because there is no slider.
- **G22:** the P1 caps above.
- **G23:** met by Director's own path rule.
- **G25, G26:** the ids of §2.3, with 7001 chosen over 7000 on purpose.
- **G1, G30:** kept by putting the proxy in a new driver.

**Departure, G24 / "nothing relies on CEC" (owner, 2026-12-08, Q3):** the
Apple TV turns HID volume into its own command to the receiver, over CEC or
IR depending on its Volume Control setting (VR8). Control4 cannot reach the
receiver through the Apple TV in any other way. If VR8 shows CEC, B relies
on it. Without CEC volume, the room keeps the receiver's own Control4
volume for every source.

## Edge cases

Research §5 lists P1 to P16. Each one is handled as follows:
- P1 (ramp caps), P2 (pacing), P3 (discrete level), P4 (no mute), P5 (no
  feedback), P9 (box asleep or session down: dropped, never wakes): handled
  above.
- **P6, linked rooms:** each room's command is one step. Pacing spaces them
  but does not merge them; VR9 says whether that is enough.
- **P7, P13, two candidates or auto-binding:** dealer setup, explained in the
  manual.
- **P8, app tiles:** documentation only; VR9 checks it.
- **P10, the box's route to the receiver:** see the departure above.
- **P11, in-line side effects:** accepted (Q4); the manual covers removal.
- **P12, proxy fixed at first install:** this contract fixes it now.
- **P14, two volume drivers bound to one companion:** both work, and each
  step is still one press.
- **P15, remote access, Halo:** VR9 checks it.
- **P16, HomePod or AirPlay speaker:** out of scope, stated in the manual.

## Live tests

Research §7. For this run:
- **VR2 to VR4:** in the scratch room, through the Windows session, read with OCR.
- **VR5:** step pacing, with the owner reading the receiver.
- **VR7:** confirms that a step does not wake the box.
- **VR9:** once a dev build is installed.
- **VR10 (optional):** probes HID codes above 19 for a mute.

Each is one step at a time, and none waits more than a minute.

## How this is built (the measured run)

The owner asked for this feature to show the local tools doing every part
they may:
- **The 4080 houtini (gemma4:12b)** reads large files instead of Claude, and
  drafts commit messages, PR bodies and CI digests.
- **The Mac houtini** drafts `ramp.lua` and its spec.
- **The GPU tools** carry the testing (`rampsim`, icons, OCR).

Claude keeps the design, the DriverWorks code and the checking of every
draft. The ledger is in the PR: Claude tokens per phase, houtini calls and
tokens offloaded, GPU busy time, and every houtini draft that needed fixing
and what the fix cost.
