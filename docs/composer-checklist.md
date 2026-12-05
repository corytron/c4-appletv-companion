# Composer checklist

What only Composer, a Navigator, a Control4 remote, the Siri Remote or the
Apple TV itself can show, as steps for the owner and the Windows session
([`composer-remote.md`](composer-remote.md)); each step is also a brief for
that session. A **Done** line under a step says when it was checked on the
house and what it showed, in the words of that day; **Open** means it has
not been checked yet. Step numbers never change once written, because
issues and Discussions cite them. What runs on the house and what is open
overall is [`status.md`](status.md); the engineering record behind each
result is [`design.md`](design.md).

**A skeleton (2026-12-04), to be completed by the v1 contract.** No build of
this driver exists to check yet. Section A holds the steps every driver
needs; the sections after it say what the companion's steps will check,
and the v1 contract (#2) writes them as numbered steps, with the property
names, action names and exact texts to expect. The Control4-side probes of
the research (K1 to K11 of [`edge-cases-control4.md`](edge-cases-control4.md),
section 7) are run from their own briefs and recorded there and in the
issue; the steps below check the finished driver.

## Before you start

- **Release builds.** A release reaches the house from GitHub
  ([`release-checklist.md`](release-checklist.md#deploy-to-the-house)):
  `tools/deploy.py start` writes the brief, and the Windows session
  downloads the package of the release from its GitHub URL (checksum
  checked) and installs it (step 1). A development build goes on the house
  only when the developer asks for a test (its `Driver Version` ends in
  `-dev`), and a release replaces it afterwards.
- **Capability changes need a reboot.** If an install makes Composer ask
  "Restart Director?", answer Yes, but it does not restart Director: the
  device keeps its old capabilities until you reboot the controller from
  System Manager (Tools > System Manager; it runs elevated, so only you can
  operate it). Then choose File » Refresh Navigators. Builds that change
  only Lua or connections take effect at once. Composer has no "Restart
  Director" command of its own.
- **Logs.** A device's Lua output is in its **Lua** tab in Composer. When a
  step asks for it, set that device's `Debug Mode` to On first and back to
  Off afterwards. A release build ships nothing to the VM; a development
  build ships its log to the dev server ([`dev-loop.md`](dev-loop.md)).
- **The Apple TV and the room are the house's.** A step that wakes the box
  or puts it to sleep, turns the room on or off, changes the volume, or
  pairs (the PIN shows on the TV) runs only when you have said the room is
  free, one step at a time, and ends with the box and the room as they
  were found. Nothing holds a connection to the box overnight for a test.
- **The stock Apple TV driver stays.** The companion runs beside Control4's
  own Apple TV driver and never replaces it; no step deletes, re-adds or
  updates the stock device. The only change to it is its two Menu tap
  settings, turned off when the companion is installed (the owner's Q13,
  [`design.md`](design.md), section 4).
- A quoted property or result text is the exact text to expect; `<…>`
  stands for a value that varies, or for a text the v1 contract has not
  written yet. Where a step does not quote, paste what you see.

The house on 2026-12-04 ([`status.md`](status.md)): the Apple TV on
Control4's stock Apple TV driver (placeholder device ids 9001 for the
driver and 9002 for its `media_player` proxy), and nothing of this driver
installed.

## A. Install and update

1. Driver » "Add or Update Driver or Agent…", select
   `appletv_companion.c4z` of the release, Open. For an update, expect
   "Update Succeeded: Drivers or agents were successfully updated:
   appletv_companion.c4z" (the text Composer Pro 3.4.2 shows for the
   owner's other drivers), and within a minute every device of this driver
   showing the new `Driver Version`; what Composer shows for the first
   install is recorded at the first install. A right-click "Update Driver"
   is only for reloading the same version ("Versions are equal. Do you want
   to overwrite…?"), and never on the stock Apple TV device.
   - **Open.**
2. The update is **in place**. Never delete and re-add the device: a
   re-added device has a new device id and an empty store (for this driver
   that means a new pairing, with the PIN on the TV), and its connections
   and every programming line that names it are gone. Expect the device's
   properties to read as before the update, `Debug Mode` unchanged, and the
   update to switch nothing: no room turned on or off, the box neither
   woken nor put to sleep.
   - **If Composer asked "Restart Director?"**: reboot the controller as
     described under "Before you start", wait until Composer has Director
     again, choose File » Refresh Navigators, then check this step again.
   - **Open.**

## To come with the v1 contract

The v1 contract numbers these steps from 3 on, under the sections below.

- **B. Adding the companion:** the device added to the room the dealer
  chooses, beside the stock Apple TV device (shown in this file as
  placeholder device id 9010, rooms "Room A" and "Room B"); the Apple TV it
  follows chosen the way the v1 contract says (found by its mDNS identity,
  with no address typed; an address only as the dealer's fallback); the
  stock driver's two Menu tap settings turned off in the same round; the
  name told apart from the stock driver in the Items search
  ("Apple TV Power Companion", manufacturer "corytron (community)").
- **C. Pairing:** the pairing started from Composer, the PIN read on the TV
  by the owner and entered as the v1 contract says, the result shown in
  the device's rows; Allow Access other than "Everyone on the Same Network"
  reported plainly instead of a silent failure; the pairing kept through an
  update in place and a Director restart, never shown in a property.
- **D. Properties:** `Driver Version` (the build number, as on the Releases
  page) and `Debug Mode` (Off), and the status rows the v1 contract adds
  (the box's power state, the connection, the last action, what needs the
  dealer's attention), each with its text.
- **E. Following the box:** a wake and a sleep with the Siri Remote shown
  in the device's rows, events and variables within seconds; the
  screensaver counted as on; Control4 programming on the driver's events
  fires once per change and never for the first reading after a start.
- **F. The room:** a wake turns a listed room that is off on with the Apple
  TV, and leaves a room on another source alone; a sleep turns the room off
  after the delay only while the Apple TV is still its source; Room Off
  puts the box to sleep when no room uses it; a room picking the Apple TV
  wakes it, with no Menu tap interrupting playback; a person's Room Off
  within seconds of an automatic switch wins; linked rooms.
- **G. Volume:** with the Apple TV as the room's source, volume from a
  Navigator and a Control4 remote reaches the receiver through the box, one
  step per press; with another source, volume behaves as before the
  companion was installed.
- **H. The stock driver beside it:** navigation, the Navigator's Apple TV
  screen and Halo voice work as before; no loop between the two drivers.
- **I. Offline, address and tvOS:** the box unplugged and back, a new
  address, a restart, a tvOS update, the pairing removed on the box: what
  the device reads for each, and that it never acts on another Apple TV.

## What to paste back

For each step: the property texts as shown, what the Navigator, the remote,
the TV and the room did, the times where asked, and the Lua output of the
device a step names (its Lua tab in Composer). When something differs from
the expectation, the exact wording matters: it tells us which code path
ran. Replace addresses, MAC addresses, the Apple TV's identifiers, Control4
device ids and room names with the placeholders of
[`scaffold-design.md`](scaffold-design.md), section 2; never paste a PIN or
a key.
