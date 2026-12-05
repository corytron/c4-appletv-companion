## {release} beta {beta} "{codename}" (build {build})

{codename_note}

**A prerelease for testing**, not a release: version {version}, built {date}, with what is coming in {release}, published so that it can be tried before it is released.
<!-- if stable -->
GitHub marks it Pre-release and never Latest, so the project's download links keep serving the stable release.
<!-- end if -->
<!-- if no stable -->
GitHub marks it Pre-release and never Latest; the project has no stable release yet.
<!-- end if -->

<!-- if stable -->
It follows the stable release [{stable}](https://github.com/corytron/c4-appletv-companion/releases/tag/v{stable_version}). The changes below are everything since then: they are what to try.
<!-- end if -->
<!-- if no stable -->
It comes before the first release of this project: there is no stable release to compare it with, and the way back is Control4's stock Apple TV driver on its own ("Going back" below). The list below is everything the driver does so far: it is what to try.
<!-- end if -->

<!-- if stable -->
### Changes since {stable_version}
<!-- end if -->
<!-- if no stable -->
### What to try
<!-- end if -->

{this_build}

### Install

Install every `.c4z` file of this prerelease through Driver ▸ "Add or Update Driver or Agent…" in Composer Pro, updating every Apple TV Power Companion device in place; never delete and re-add one (that loses its pairing with the Apple TV, its settings and every connection and programming line that names it). When the changes above say the driver's capabilities changed, reboot the controller from System Manager afterwards: on OS 3.x, Composer's "Restart Director?" does not load them.
<!-- if no stable -->
The first time there is no device to update yet: add an Apple TV Power Companion device beside the stock Apple TV driver's device for the same Apple TV, which stays installed and keeps navigation and voice. The driver's Documentation tab says how to pair it with the PIN the Apple TV shows, which room it may act on, and which of the stock driver's settings to switch off once it runs (Send Menu Tap on ON and Send Menu Tap/Hold on OFF).
<!-- end if -->

### Going back

<!-- if stable -->
Install every `.c4z` file of the [latest stable release](https://github.com/corytron/c4-appletv-companion/releases/latest) the same way: through "Add or Update Driver or Agent…", in place, never deleting an Apple TV Power Companion device. Going back to an older build has not been tested yet, so afterwards read the device's properties and try waking and sleeping the Apple TV and switching its room on and off rather than assume. A driver that only this prerelease has is not among those files: delete its devices in Composer if you go back for good. Programming lines that use a command, an event, a variable or a condition that only this prerelease has point at nothing after going back: disable or delete them first.
<!-- end if -->
<!-- if no stable -->
There is no stable release to go back to yet: the way back is Control4's stock Apple TV driver on its own, which stays installed throughout. Delete this driver's device, or keep it with no room to act on; move back any connection the Documentation tab had you move to it; and switch the stock driver's Send Menu Tap on ON and Send Menu Tap/Hold on OFF back on if the room relied on them to wake the Apple TV. Afterwards try the room's Apple TV source on and off rather than assume.
<!-- end if -->

### Feedback

Report what you tried and what you saw with the [Beta feedback form](https://github.com/corytron/c4-appletv-companion/issues/new?template=beta-feedback.yml), or tell the person who sent you this link. Replace LAN addresses and the Apple TV's identifiers (its device id and the UUIDs it announces on the network) with placeholders, and never paste pairing credentials. Report a security problem privately, as the [security policy](https://github.com/corytron/c4-appletv-companion/security/policy) says, never in an issue.

### Verify a download

```sh
sha256sum -c SHA256SUMS.txt
for f in *.c4z; do gh attestation verify "$f" --repo corytron/c4-appletv-companion --signer-workflow corytron/c4-appletv-companion/.github/workflows/release.yml; done
```

`gh` 2.102.0 or newer, in the folder that holds every file of the prerelease. `manifest.json` names the build, the commit and each package's sha256.

### License

Apache License 2.0 (LICENSE and NOTICE travel inside each `.c4z`). Apple, Apple TV and tvOS are trademarks of Apple Inc. AirPlay and HomeKit are trademarks of Apple Inc. as well; Control4, Composer and DriverWorks are trademarks of Snap One, LLC. This project is not affiliated with, endorsed by or supported by Apple or Snap One.
