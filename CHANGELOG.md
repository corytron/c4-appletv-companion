# Changelog

Every release of the Apple TV Companion driver for Control4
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

### Added
- A first, empty driver, `appletv_companion.c4z`, listed in Composer as
  **Apple TV Companion**: it shows its Driver Version and a Debug Mode
  setting, and its Documentation tab says that it is not ready for use. It
  does not talk to an Apple TV yet (#1).
- The design the driver will be built to: it runs beside Control4's stock
  Apple TV driver, finds the Apple TV on the local network by its identity,
  pairs with it once and follows its real power state over Apple's Companion
  protocol; the corner cases on the Apple TV and the Control4 side that
  decide when it may turn a room on or off; and what it needs set on the
  Apple TV (Allow Access: Everyone on the Same Network) and on the stock
  driver (Send Menu Tap on ON and Send Menu Tap/Hold on OFF switched off)
  (#2).
