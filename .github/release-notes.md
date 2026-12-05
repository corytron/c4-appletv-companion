## {version} "{codename}" (build {build})

{codename_note}

Released {date}.

Install every `.c4z` file of the release through Driver ▸ "Add or Update Driver or Agent…" in Composer Pro, updating every Apple TV Power Companion device in place; never delete and re-add one (that loses its pairing with the Apple TV, its settings and every connection and programming line that names it). When the changes below say the driver's capabilities changed, reboot the controller from System Manager afterwards: on OS 3.x, Composer's "Restart Director?" does not load them.

### New in build {build}

{this_build}

### What you get

- **Apple TV Power Companion** driver: runs beside Control4's stock Apple TV driver and follows the Apple TV's real power state, read from the box itself over the local network (Apple's Companion protocol), so that waking the Apple TV brings its room's video up, putting it to sleep turns the room off, and turning the room off in Control4 puts the Apple TV to sleep. What it does in detail, its properties, its actions and what it needs set on the Apple TV and on the stock driver are in the owner's manual on its Documentation tab.

The driver's Documentation tab ends with the full list of releases.

### Requirements

- A Control4 controller on OS 3.4.1 or newer (the driver needs its lua-openssl), managed with Composer Pro. Tested on OS 3.4.3 with Composer Pro 3.4.2 and an Apple TV 4K (3rd generation) on tvOS 27.2.1; OS 4.x has not been tried.
- An Apple TV on the controller's network with Allow Access set to Everyone on the Same Network, paired once with the PIN it shows, and Control4's stock Apple TV driver for it with its Send Menu Tap on ON and Send Menu Tap/Hold on OFF switched off; the Documentation tab lists the rest. The driver talks to the Apple TV directly: no internet access and no Apple account are needed.

### Verify a download

```sh
sha256sum -c SHA256SUMS.txt
for f in *.c4z; do gh attestation verify "$f" --repo corytron/c4-appletv-companion --signer-workflow corytron/c4-appletv-companion/.github/workflows/release.yml; done
```

`gh` 2.102.0 or newer, in the folder that holds every file of the release. `manifest.json` names the build, the commit and each package's sha256.

### Earlier builds of {version}

{history}

Every release so far: [CHANGELOG.md](https://github.com/corytron/c4-appletv-companion/blob/main/CHANGELOG.md).

### License

Apache License 2.0 (LICENSE and NOTICE travel inside each `.c4z`). Apple, Apple TV and tvOS are trademarks of Apple Inc. AirPlay and HomeKit are trademarks of Apple Inc. as well; Control4, Composer and DriverWorks are trademarks of Snap One, LLC. This project is not affiliated with, endorsed by or supported by Apple or Snap One.
