"""Prototype (VM only): list Apple TVs found by multicast mDNS, with their services and TXT records.

Read-only: it sends mDNS queries to the multicast group and contacts no device directly.
Output holds LAN data: write it under local/, never into a tracked file.

    .venv/bin/python -I tools/proto/scan.py [timeout_s]
"""

import asyncio
import sys

import pyatv


async def main(timeout):
    loop = asyncio.get_running_loop()
    atvs = await pyatv.scan(loop, timeout=timeout)
    for conf in atvs:
        print(f"== {conf.name}  address={conf.address}  identifier={conf.identifier}")
        print(f"   deep_sleep={conf.deep_sleep}  model={conf.device_info.model}  os={conf.device_info.version}")
        for svc in conf.services:
            print(f"   {svc.protocol.name:10} port={svc.port} pairing={svc.pairing.name}")
            for k, v in sorted(svc.properties.items()):
                print(f"      {k}={v}")
    if not atvs:
        print("nothing found")


if __name__ == "__main__":
    asyncio.run(main(int(sys.argv[1]) if len(sys.argv) > 1 else 5))
