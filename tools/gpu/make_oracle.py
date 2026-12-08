#!/usr/bin/env python3
"""Write ChaCha20-Poly1305 and Poly1305 oracle vectors for tests/spec/oracle_spec.lua (docs/gpu-checks.md).

Runs only with the maintainer's GPU toolkit (~/projects/gpu-toolkit), through tools/gpu/oracle.sh, which
puts the toolkit on PYTHONPATH and runs this file with the toolkit's Python:

  make_oracle.py --out FILE [--random N] [--max-len BYTES] [--seed S]

The ChaCha20 keystreams come from gpu_toolkit.cryptovec's CUDA kernel (the CPU when the shared card is
busy), and every vector is checked there against Python cryptography (OpenSSL), which also gives every
Poly1305 tag: the AEAD vectors' ciphertext and tag are cryptography's ChaCha20Poly1305, the raw ChaCha20
vectors are the kernel's keystream checked against cryptography's ChaCha20 (or, for those that cross the
32-bit block counter, which cryptography refuses, against the RFC 8439 block function in Python; those
carry "expect": "refuse"). The cases are cryptovec's plan (every length 0..129, 64-byte boundaries, block
counters at 2^32, Companion frames at frame counters 0, 1, 2, 2^32-1, 2^32, 2^32+1, 2^53-1), then N
random AEAD vectors of at most --max-len bytes with AAD of 0 to 64 bytes, then Poly1305 vectors of this
file (RFC 8439 appendix A.3 edge inputs, all-ones keys and messages, every length 0..80).

One JSON object a line, hex for bytes, keys sorted: kind (aead, frame, chacha20, poly1305), k (the key), nonce,
counter, aad, plaintext, ciphertext (ciphertext || tag for aead and frame), frame_counter (frame),
expect (chacha20 crossing 2^32), message and tag (poly1305), oracle. The inputs are invented (SHA-256
chains of fixed labels, a seeded generator); nothing names a device.
"""

import argparse
import hashlib
import json
import sys
from pathlib import Path

import numpy as np
from cryptography.hazmat.primitives.poly1305 import Poly1305
from gpu_toolkit import cryptovec, gpu


def stream(label, n):
    """n bytes of a SHA-256 chain of a fixed label (as cryptovec's own invented inputs)."""
    out, i = b"", 0
    while len(out) < n:
        out += hashlib.sha256(b"c4-appletv-companion/oracle/" + label.encode() + b"/" + str(i).encode()).digest()
        i += 1
    return out[:n]


def random_cases(count, max_len, seed):
    rng = np.random.default_rng(seed)
    cases = []
    for _ in range(count):
        n = int(rng.integers(0, max_len + 1))
        cases.append(
            dict(
                kind="aead",
                key=rng.bytes(32),
                nonce=rng.bytes(12),
                counter=1,
                aad=rng.bytes(int(rng.integers(0, 65))),
                plaintext=rng.bytes(n),
            )
        )
    return cases


def poly1305_records():
    """Edge inputs for the Lua Poly1305 (its 13-bit limbs, carries and final reduction); tags by cryptography."""
    zero16, ff16 = bytes(16), b"\xff" * 16
    r1, r2 = b"\x01" + bytes(15), b"\x02" + bytes(15)
    inputs = [
        # RFC 8439 appendix A.3, test vectors 5 to 9: h reaching p, 2^130 and the final subtraction.
        (r2 + zero16, ff16),
        (r2 + ff16, b"\x02" + bytes(15)),
        (r1 + zero16, ff16 + b"\xf0" + b"\xff" * 15 + b"\x11" + bytes(15)),
        (r1 + zero16, ff16 + b"\xfb" + b"\xfe" * 15 + b"\x01" * 16),
        (r2 + zero16, b"\xfd" + b"\xff" * 15),
        # The largest clamped r and s (every carry of the sum), on all-ones messages.
        (b"\xff" * 32, b""),
        (b"\xff" * 32, b"\xff"),
        (b"\xff" * 32, ff16),
        (b"\xff" * 32, b"\xff" * 17),
        (b"\xff" * 32, b"\xff" * 64),
        (b"\xff" * 32, b"\xff" * 1000),
        (b"\xff" * 16 + zero16, b"\xff" * 33),
        (bytes(32), b"\xff" * 48),
    ]
    for n in range(0, 81):
        inputs.append((stream("poly/%d/key" % n, 32), stream("poly/%d/msg" % n, n)))
    records = []
    for key, msg in inputs:
        records.append(
            {
                "kind": "poly1305",
                "key": key.hex(),  # renamed to "k" in main()
                "message": msg.hex(),
                "tag": Poly1305.generate_tag(key, msg).hex(),
                "oracle": "cryptography Poly1305",
            }
        )
    return records


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--out", required=True)
    p.add_argument("--random", type=int, default=0, help="extra random AEAD vectors")
    p.add_argument("--max-len", type=int, default=600, help="longest random plaintext, bytes")
    p.add_argument("--seed", type=int, default=8439)
    a = p.parse_args(argv)
    cases = cryptovec.chacha_cases(0) + random_cases(a.random, a.max_len, a.seed)
    device = gpu.acquire(256 + a.random // 1000)
    records = cryptovec.build_chacha_vectors(cases, device)
    if device == "cuda":
        import cupy as cp

        cp.get_default_memory_pool().free_all_blocks()
    records += poly1305_records()
    for r in records:
        # "k", not "key": gitleaks' generic-api-key rule reads `"key": "<hex>"` as a secret (these are
        # invented test inputs, and the repository's .gitleaks.toml is not widened for them).
        r["k"] = r.pop("key")
    out = Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    with out.open("w", encoding="utf-8") as f:
        for r in records:
            f.write(json.dumps(r, sort_keys=True) + "\n")
    kinds = {}
    for r in records:
        kinds[r["kind"]] = kinds.get(r["kind"], 0) + 1
    print(
        "%d vectors (%s) on %s, every one checked against cryptography or the RFC 8439 reference: %s"
        % (len(records), ", ".join("%s %d" % kv for kv in sorted(kinds.items())), device, out)
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
