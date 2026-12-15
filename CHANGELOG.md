# Changelog

Every release of the Apple TV Power Companion driver for Control4
(`appletv_companion.c4z`), newest first, with what changed since the release
before it, written for the people who install and use it. A version X.Y is
the GitHub release tagged `vX.Y` and has its own name, which every build of
it keeps; the release notes say what the name means. A version can be
published as several builds: the build number is the commit count of the
released commit and the Driver Version that Composer shows for the device,
and a newer build of a version replaces the files of its release. Unreleased
collects what the next release changes. Prereleases for testers
(X.Y-beta.N), development builds and builds installed only for tests are not
listed; what a prerelease brought is in the release that follows it.

## Unreleased

## 1.2 "Knox", build 112 (2026-12-14)

### Changed
- Turning the room off now puts an awake Apple TV to sleep even when the
  room was on another source, as it already did when the room was on the
  Apple TV (with Sleep At Room Off on). Switching to another source still
  leaves the Apple TV awake, so it used to stay awake once the room was
  turned off, and the next press of its remote did not bring the room up.
- A Room Off in the second or so while the Apple TV is waking now puts it
  to sleep once it is awake, instead of leaving it on with the room off. A
  wake started after the Room Off is left alone.

### Fixed
- The 2-minute reset after a controller restart is no longer cancelled
  when another device connects to the Apple TV. The Apple TV repeats its
  media status to every connected device whenever one connects, and the
  driver took that repeat for someone using it. The repeat also no longer
  holds up Sleep After AirPlay.

## 1.2 "Knox", build 105 (2026-12-13)

### Fixed
- Every network connection to the Apple TV is now closed, however it ends.
  A connection the Apple TV refused, dropped or ended was left open on the
  controller. The controller has a limit on open connections that all
  drivers share, so the leftovers could add up (#88).

## 1.2 "Knox", build 101 (2026-12-11)

### Added
- When the driver starts, the controller restarts or the connection comes
  back and the Apple TV is awake with the room off, the driver puts the
  Apple TV back to sleep after 2 minutes unless it is used or the room
  changes, so the next wake starts the room as usual (#76).
- When the connection comes back, a Wake the driver sent in the last 20 s
  that never reached the Apple TV is sent again, and an Apple TV found asleep
  with the room still on it turns the room off after Room Off Delay (#76).
- Before a timed sleep (Sleep After AirPlay, the 2-minute reset), the driver
  first asks the Apple TV for its state. The sleep goes out only if the
  Apple TV answers, so a silent connection never puts to sleep an Apple TV
  that someone may be using (#76).

### Changed
- The driver now checks the connection every 15 s while the Apple TV sleeps,
  as it already did while it was awake. A connection that went silent while
  asleep made the driver miss a wake. A wake the Apple TV did not report is
  now found within 15 s and turns the room on as a reported one does (#76).

### Fixed
- Sleep After AirPlay handles rare overlaps better (found by the room
  simulation, #77). A new cast that starts just as another ends is no
  longer taken for the end. An app opened during the wait means a later
  cast no longer puts the Apple TV to sleep. When the network does not say
  whether a cast ended, the Apple TV is kept on.

## 1.1 "Walker", build 87 (2026-12-08)

### Added
- Sleep After AirPlay: when a video cast from a phone or a Mac desktop
  extended or mirrored to the TV wakes a sleeping Apple TV, the Apple TV goes
  back to sleep 20 s after AirPlay ends, and the room turns off with it. A new
  cast, an app opened on the Apple TV or the Siri Remote picked up in those
  20 s keeps it on; an Apple TV that was already on when AirPlay started stays
  at its home screen, as before. New property **Sleep After AirPlay (s)**
  (0 turns it off) (#68).

## 1.0 "Juliette", build 69 (2026-12-08)

### Fixed
- After a wake that did not take, selecting the Apple TV again within 20 s
  wakes it again; before, no new wake was sent and the room stayed on a
  sleeping Apple TV (#57).

## 1.0 "Juliette", build 65 (2026-12-08)

### Changed
- The guard against runaway room changes allows 6 automatic changes in
  2 minutes, then pauses for 10 minutes (was 4 in 10 minutes, then 30), so
  turning the Apple TV on and off a few times with the remote no longer
  pauses the room automation (#52).

### Fixed
- When the room selects the Apple TV and its wake does not take (for
  example, it is put back to sleep with the remote within a few seconds),
  the room no longer stays on a sleeping Apple TV: it turns off after
  Room Off Delay (#52).
- A remote sleep shortly after the driver's own sleep is no longer answered
  with a wake when the room selected the Apple TV meanwhile (#52).

## 1.0 "Juliette", build 61 (2026-12-08)

### Fixed
- Waking the Apple TV turns the room on even right after a false wake sign
  (such as a Top Shelf refresh) turned the room on and off again; before, a
  wake within about 20 s of that sign left the room off (#47).
- A Room Off no longer puts the Apple TV back to sleep when it slept by
  itself and was woken again within the 5 s after the Room Off (#47).

## 1.0 "Juliette", build 57 (2026-12-08)

### Fixed
- The driver notices when the Apple TV keeps its connection but stops
  reporting its power, and recovers by itself: it asks the Apple TV for its
  state when a wake it sent is not confirmed within 10 seconds, or when the
  Apple TV sends anything while the driver believes it asleep, acts on what
  it answers and asks it to report its power again, and reconnects at once
  if it does not answer. Before, a remote wake or sleep could be missed for
  hours until **Reconnect Now** (#42).

## 1.0 "Juliette", build 52 (2026-12-05)

### Fixed
- Pairing no longer fails about once in 256 tries: the driver now computes
  the pairing proof the way Apple's own code does when the Apple TV's key
  begins with a zero byte, and if a pairing still fails in that rare case it
  asks for one more try instead of reporting a wrong PIN (#24).

## 1.0 "Juliette", build 48 (2026-12-04)

### Changed
- The driver is now called **Apple TV Power Companion**, with a new icon in
  Composer: the Siri Remote in pixel art with lightning around it. It is the
  same driver and file, `appletv_companion.c4z`, and updates in place (#34).

## 1.0 "Juliette", build 44 (2026-12-04)

### Changed
- The manual and the README describe 1.0 as released, no longer as a beta
  (#30).

## 1.0 "Juliette", build 40 (2026-12-04)

### Added
- **Apple TV Power Companion**, `appletv_companion.c4z`: a driver that runs beside
  Control4's own Apple TV driver and knows the Apple TV's real power state,
  read from the Apple TV itself over the local network (#1, #2).
- It finds the Apple TV by itself (mDNS, no address to type; an Address
  setting remains for networks that block multicast) and pairs with it once:
  run Pair With Apple TV and type the PIN the TV shows into Pairing PIN. The
  keys stay on the controller, encrypted; nothing goes to the internet (#2).
- It follows the Apple TV's power the moment it changes (asleep, awake, or
  screensaver, which counts as on), shown in Power and as the variables
  POWER_STATE, AWAKE and CONNECTED, with events and conditionals for
  programming (#2).
- With Room Automation on, for the one room you pick: waking the Apple TV
  with its remote turns the room on to the Apple TV if the room is off;
  putting it to sleep turns the room off 2 s later if the Apple TV is still
  the room's source; turning the room off in Control4 puts the Apple TV to
  sleep 5 s later; selecting the Apple TV in the room wakes it. A person's
  Room Off always wins, and the driver never acts on the first reading after
  it connects (#2).
- Requirements: Control4 OS 3.4.1 or later (tested on 3.4.3); on the Apple
  TV, Settings, AirPlay and HomeKit, Allow Access set to Everyone on the Same
  Network; on Control4's Apple TV driver, Send Menu Tap on ON and Send Menu
  Tap/Hold on OFF set to False (#2).

### Changed
- Since 1.0-beta.1, waking the Apple TV turns the room on right after the
  button press: the driver acts on the Apple TV's first sign of a wake,
  about 4 s before the Apple TV reports it, instead of about 1 s after the
  report. Apple TV Woke still fires when the wake is reported. If no wake
  follows within 10 s, the room is turned off again, unless someone changed
  the room in the meantime (#19).
- Since 1.0-beta.1, Room Off Delay (s) defaults to 2 s instead of 5 s: the
  room turns off 2 s after the Apple TV goes to sleep. Check the setting on
  a device installed with 1.0-beta.1 (#19).
