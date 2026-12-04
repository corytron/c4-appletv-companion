"""Prototype (VM only): pair the Companion protocol with one Apple TV.

Starts pair-setup (the Apple TV shows a PIN), waits up to 5 minutes for the PIN to be
written to the PIN file, finishes pairing and stores the credentials (mode 0600).

    .venv/bin/python -I tools/proto/pair.py <identifier> <pin_file> <credentials_file>

The identifier is the one tools/proto/scan.py prints. Credentials and the PIN file live
under local/ (gitignored); never print or commit them.
"""

import asyncio
import json
import os
import sys
import time

import pyatv
from pyatv.const import Protocol


async def main(identifier, pin_file, cred_file):
    loop = asyncio.get_running_loop()
    atvs = await pyatv.scan(loop, identifier=identifier, timeout=5)
    if not atvs:
        sys.exit("device not found")
    conf = atvs[0]
    pairing = await pyatv.pair(conf, Protocol.Companion, loop, name="c4-appletv-companion proto")
    try:
        await pairing.begin()
        print("pairing started; device_provides_pin =", pairing.device_provides_pin, flush=True)
        deadline = time.monotonic() + 300
        while not os.path.exists(pin_file):
            if time.monotonic() > deadline:
                sys.exit("no PIN within 5 minutes")
            await asyncio.sleep(0.5)
        with open(pin_file, encoding="ascii") as fh:
            pin = fh.read().strip()
        os.remove(pin_file)
        pairing.pin(int(pin))
        await pairing.finish()
        if not pairing.has_paired:
            sys.exit("pairing failed")
        fd = os.open(cred_file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="ascii") as fh:
            json.dump({"identifier": identifier, "companion": pairing.service.credentials}, fh)
        print("paired; credentials stored", flush=True)
    finally:
        await pairing.close()


if __name__ == "__main__":
    asyncio.run(main(*sys.argv[1:4]))
