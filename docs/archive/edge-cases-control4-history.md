# edge-cases-control4: history moved out of `edge-cases-control4.md`

Moved from [`edge-cases-control4.md`](../edge-cases-control4.md) on 2026-12-08 to keep that contract under 40 KB; current decisions stay there. Nothing here is a current rule.

## 6. Decisions for the owner

These refine the open questions of [`design.md`](../design.md) section 4; each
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
