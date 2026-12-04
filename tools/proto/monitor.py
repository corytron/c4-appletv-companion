"""Prototype (VM only): hold one Companion-only connection and log every power change.

    .venv/bin/python -I tools/proto/monitor.py <credentials_file> <log_file> <command_file>

Finds the box by its identifier (multicast mDNS), connects with the Companion protocol
only (no AirPlay, RAOP or MRP service in the config), and appends one line per event to
the log, with a millisecond timestamp. pyatv's Companion debug log goes to <log>.debug.

Commands, one per line written to <command_file> (the file is consumed):
    sleep | wake | screensaver | state | volume_up | volume_down | quit
It never reconnects by itself: a lost connection is logged and the script ends.
"""

import asyncio
import json
import logging
import os
import sys
import time

import pyatv
from pyatv import conf
from pyatv.const import Protocol
from pyatv.interface import DeviceListener, PowerListener


def stamp():
    t = time.time()
    return time.strftime("%H:%M:%S", time.localtime(t)) + f".{int(t * 1000) % 1000:03d}"


class Log(PowerListener, DeviceListener):
    def __init__(self, path, done):
        self.path = path
        self.done = done

    def write(self, text):
        with open(self.path, "a", encoding="utf-8") as fh:
            fh.write(f"{stamp()} {text}\n")

    def powerstate_update(self, old_state, new_state):
        self.write(f"POWER {old_state.name} -> {new_state.name}")

    def connection_lost(self, exception):
        self.write(f"CONNECTION LOST {exception!r}")
        self.done.set()

    def connection_closed(self):
        self.write("CONNECTION CLOSED")
        self.done.set()


async def main(cred_file, log_file, cmd_file):
    with open(cred_file, encoding="ascii") as fh:
        creds = json.load(fh)
    handler = logging.FileHandler(log_file + ".debug")
    handler.setFormatter(logging.Formatter("%(asctime)s %(name)s %(message)s"))
    logging.getLogger("pyatv.protocols.companion").addHandler(handler)
    logging.getLogger("pyatv.protocols.companion").setLevel(logging.DEBUG)

    loop = asyncio.get_running_loop()
    done = asyncio.Event()
    log = Log(log_file, done)
    found = await pyatv.scan(loop, identifier=creds["identifier"], timeout=5)
    if not found:
        log.write("NOT FOUND")
        return
    scanned = found[0]
    comp = scanned.get_service(Protocol.Companion)
    config = conf.AppleTV(scanned.address, scanned.name)
    config.add_service(
        conf.ManualService(comp.identifier, Protocol.Companion, comp.port, comp.properties,
                           credentials=creds["companion"]))
    log.write(f"CONNECTING port={comp.port} deep_sleep={scanned.deep_sleep}")
    t0 = time.monotonic()
    atv = await pyatv.connect(config, loop, protocol=Protocol.Companion)
    log.write(f"CONNECTED in {int((time.monotonic() - t0) * 1000)} ms; power={atv.power.power_state.name}")
    atv.power.listener = log
    atv.listener = log
    try:
        while not done.is_set():
            if os.path.exists(cmd_file):
                with open(cmd_file, encoding="ascii") as fh:
                    cmds = [c.strip() for c in fh if c.strip()]
                os.remove(cmd_file)
                for cmd in cmds:
                    log.write(f"CMD {cmd}")
                    if cmd == "quit":
                        return
                    try:
                        if cmd == "sleep":
                            await atv.power.turn_off()
                        elif cmd == "wake":
                            await atv.power.turn_on()
                        elif cmd == "screensaver":
                            await atv.remote_control.screensaver()
                        elif cmd == "volume_up":
                            await atv.audio.volume_up()
                        elif cmd == "volume_down":
                            await atv.audio.volume_down()
                        elif cmd == "state":
                            log.write(f"STATE power={atv.power.power_state.name}")
                        log.write(f"CMD {cmd} sent")
                    except Exception as ex:  # noqa: BLE001 - log everything the prototype meets
                        log.write(f"CMD {cmd} failed: {ex!r}")
            try:
                await asyncio.wait_for(done.wait(), 0.25)
            except asyncio.TimeoutError:
                pass
    finally:
        atv.close()
        log.write("CLOSED by script")


if __name__ == "__main__":
    asyncio.run(main(*sys.argv[1:4]))
