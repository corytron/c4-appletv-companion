"""Prototype (VM only): generate the codec test vectors from pyatv's own code.

    .venv/bin/python -I tools/proto/vectors_codec.py [--check]

Writes tests/fixtures/opack_vectors.lua, tests/fixtures/tlv8_vectors.lua and tests/fixtures/frame_vectors.lua, which
tests/spec/{opack,tlv8,frame}_spec.lua read (docs/v1-design.md §3.2). Every byte string in them is produced here by
pyatv 0.18.0 (MIT) itself, imported from .venv:

  * pyatv/support/opack.py: pack and unpack;
  * pyatv/auth/hap_tlv8.py: write_tlv and read_tlv;
  * the Companion stack, run end to end against a scripted box: protocols/companion/api.py (CompanionAPI builds every
    message), protocol.py (CompanionProtocol.send_opack and exchange_opack add the transaction ids) and connection.py
    (CompanionConnection.send and data_received frame, encrypt and decrypt; enable_encryption with 12-byte nonces).
    The box is a second CompanionConnection, so its replies are framed and sealed by pyatv too.

The exceptions are written out below and checked rather than generated: the bytes this driver's OPACK encoder must
write where pyatv's encoder errs (see the header of src/appletv_companion/atv/opack.lua), each checked with pyatv's
decoder, and the research note's own byte strings (docs/research/companion-protocol.md §3.4, §5.1, §6.1 and §2.3),
which the generated frames must reproduce.

Every key, id, salt, PIN-derived value and payload is invented (docs/v1-design.md §3.2): nothing here reads local/,
listens on or talks to the network. --check regenerates in memory and exits 1 if a file on disk differs.
CI never runs or imports this script (pyatv is a VM-only prototype dependency, tools/proto/requirements.txt).
"""

import argparse
import asyncio
import logging
import math
import pathlib
import sys
import types
import uuid

import pyatv.const
from pyatv.auth.hap_tlv8 import TlvValue, read_tlv, write_tlv
from pyatv.protocols.companion import api as companion_api
from pyatv.protocols.companion.api import CompanionAPI, HidCommand
from pyatv.protocols.companion.connection import CompanionConnection, FrameType
from pyatv.protocols.companion.protocol import CompanionProtocol
from pyatv.support import opack
from pyatv.support.opack import _sized_int

ROOT = pathlib.Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "tests" / "fixtures"
PYATV_VERSION = f"{pyatv.const.MAJOR_VERSION}.{pyatv.const.MINOR_VERSION}.{pyatv.const.PATCH_VERSION}"
TWO53 = 2**53
# A frame type pyatv's FrameType does not list: send() needs only its .value.
UNKNOWN_TYPE = types.SimpleNamespace(value=0x02)

# Invented session keys: the ClientEncrypt-main and ServerEncrypt-main of the research note's invented pair-verify
# vector (docs/research/companion-protocol.md §6.4), so its worked example (§2.3) can be checked here.
CLIENT_TO_BOX = bytes.fromhex("c9cb850031c1b0a4b20c44cf724478c78b34011fd99b77c5dc674dc8dca0b8b9")
BOX_TO_CLIENT = bytes.fromhex("5c018d30cbfb30859a8c94e7decce9efc96948c82db2bcc64dfe7982dbcc3b42")

# Invented identities (research §3.4): the client id, the rp id and the pyatv defaults it names.
CLIENT_ID = b"00000000-0000-4000-8000-000000000001"
ATV_ID = b"00000000-0000-4000-8000-0000000000AA"
CREDENTIALS = ":".join(x.hex() for x in (bytes(32), bytes([0x33]) * 32, ATV_ID, CLIENT_ID))


def _named_hex(text):
    """{name: hex} from lines of a name followed by indented hex lines."""
    table, name = {}, None
    for line in text.strip("\n").splitlines():
        if line.startswith(" "):
            table[name] += line.strip()
        else:
            name = line.strip()
            table[name] = ""
    return table


# The research note's frames (§3.4 plaintext session frames, §5.1 and §6.1 pairing M1, the docs' PV M4 capture shape,
# §2.3 sealed frames): generated frames must equal them byte for byte.
RESEARCH = _named_hex(
    """
FetchAttentionState
    08000026e4425f69534665746368417474656e74696f6e5374617465425f740a425f63e0425f78313412
_interest SystemStatus
    08000035e4425f69495f696e746572657374425f7409425f63e14a5f7265674576656e7473d14c53797374656d537461
    747573425f78313512
_interest TVSystemStatus
    08000037e4425f69495f696e746572657374425f7409425f63e14a5f7265674576656e7473d14e545653797374656d53
    7461747573425f78313612
_interest _iMC
    0800002de4425f69495f696e746572657374425f7409425f63e14a5f7265674576656e7473d1445f694d43425f783137
    12
_hidC Wake release
    08000021e4425f69455f68696443425f740a425f63e2455f684274530aa115425f78313812
_hidC Sleep release
    08000021e4425f69455f68696443425f740a425f63e2455f684274530aa114425f78313912
_hidC Wake press
    08000021e4425f69455f68696443425f740a425f63e2455f6842745309a115425f78313a12
_sessionStart
    0800004be4425f694d5f73657373696f6e5374617274425f740a425f63e2455f737276545a636f6d2e6170706c652e74
    7672656d6f74657365727669636573445f7369643240e20100425f78313b12
TVRCSessionStart
    0800003ae4425f69505456524353657373696f6e5374617274425f740a425f63e15250726f746f636f6c56657273696f
    6e4b657943312e32425f78313c12
_touchStart
    0800003de4425f694b5f746f7563685374617274425f740a425f63e3475f686569676874360000000000408f40445f74
    466c08465f7769647468a5425f78313d12
_tiStart
    0800001be4425f69485f74695374617274425f740a425f63e0425f78313e12
_systemInfo
    080000b4e4425f694b5f73797374656d496e666f425f740a425f63ea435f626608435f6366310002455f636c466c3080
    a04c303132333435363738396162465f6964734944912430303030303030302d303030302d343030302d383030302d30
    3030303030303030303031465f70756249445146463a37303a37393a36313a37343a3736435f7366310001435f737646
    3137302e3138456d6f64656c4a6950686f6e6531302c36446e616d65457079617476425f78313f12
_sessionStop
    0800004ee4425f694c5f73657373696f6e53746f70425f740a425f63e2455f737276545a636f6d2e6170706c652e7476
    72656d6f74657365727669636573445f7369643340e20100b3150000425f78314012
PS M1
    03000019e3435f706476000100060101455f7077547909425f78310001
PV M1
    05000039e3435f706491250601010320000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f
    455f617554790c425f78310001
PV M4
    06000009e1435f706473060104
sealed FetchAttentionState c=0
    08000036a2708b10ea0698507b0f5f7ea510e923e450b1325931b0c375a2184282e2b454cd70c21bc79346b867eb0190
    0ca7d2a95ddf3757f611
sealed FetchAttentionState c=1
    08000036f9a9b42e78b20532f781f99676b5f6b5e6d13c28528bb03aaa4a9e86589520570f7b9f898c51823aa4006fc3
    71d61eca1ac0ba2fd79c
sealed SystemStatus 1 c=0
    0800003806731e764166641144fe02c634c23fcd68e5c38c918299ccb35292c7ce4c11f65556302879f44cef88e675cd
    0ae0a3514ff576a2001a84c5
"""
)

# The box's replies of research §3.4, as decode vectors (the research note's invented values).
RESEARCH_REPLIES = _named_hex(
    """
response {}
    e3425f63e0425f740b425f78313412
response {state:3}
    e3425f63e14573746174650b425f740b425f78313412
error No request handler
    e6425f69534665746368417474656e74696f6e5374617465425f78313412425f740b435f656331c6e5435f65644d5250
    4572726f72446f6d61696e435f656d524e6f20726571756573742068616e646c6572
event SystemStatus 1
    e4425f694c53797374656d537461747573425f78320ed2962f425f63e145737461746509425f7409
_sessionStart response
    e3425f63e1445f73696432ee3b0e56425f740b425f78313b12
"""
)

# Bytes this driver's encoder writes where pyatv's encoder does not, each with the value pyatv's decoder must read
# from them: pyatv's encoder also puts lists and dicts in its object table, so a value repeated after a nested
# container gets a pointer one entry too far (research §3.2); the decoder's table, which atv/opack.lua keeps in both
# directions, has no containers.
ENCODER_FIXES = [
    (
        "a value repeated after a nested dict points past no container",
        {"_c": {"x": 1}, "_i": "foo", "_t": "foo"},
        "e3425f63e1417809425f6943666f6f425f74a3",
    ),
    (
        "a value repeated after a nested list points past no container",
        {"a": ["xy"], "b": "zz", "c": "zz", "d": "xy"},
        "e44161d14278794162427a7a4163a34164a1",
    ),
]


# Values pyatv's encoder writes and its own decoder refuses: -1 is 0x07, which _unpack has no branch for (research
# §3.1). atv/opack.lua reads it.
PYATV_CANNOT_READ = {"integer -1, one byte 0x07"}


def pattern(n, seed):
    """Invented bytes: n bytes of a simple sequence, distinct per seed."""
    return bytes((seed + 37 * i + (i >> 8)) % 256 for i in range(n))


class Rep:
    """A long string or data value written to the fixture as unit * count."""

    def __init__(self, unit, count):
        self.unit, self.count = unit, count

    def value(self):
        return self.unit * self.count


# --------------------------------------------------------------------------- Lua text


def lua_str(b):
    out = ['"']
    for c in b:
        if c == 0x22:
            out.append('\\"')
        elif c == 0x5C:
            out.append("\\\\")
        elif 0x20 <= c < 0x7F:
            out.append(chr(c))
        else:
            out.append(f"\\{c:03d}")
    out.append('"')
    return "".join(out)


def lua_float(x):
    if math.isnan(x):
        return '"nan"'
    if math.isinf(x):
        return '"inf"' if x > 0 else '"-inf"'
    if x == 0 and math.copysign(1, x) < 0:
        return '"-0"'
    return repr(x)


def node(v, sized=False):
    """The fixture notation of a Python OPACK value (the spec's header lists the forms)."""
    if v is None:
        return '{ "null" }'
    if isinstance(v, bool):
        return '{ "bool", true }' if v else '{ "bool", false }'
    if isinstance(v, Rep):
        if isinstance(v.unit, str):
            return f'{{ "strrep", {lua_str(v.unit.encode())}, {v.count} }}'
        return f'{{ "datarep", "{v.unit.hex()}", {v.count} }}'
    if isinstance(v, int):
        size = getattr(v, "size", None)
        if sized and size:
            return f'{{ "sized", {int(v)}, {size} }}'
        if -TWO53 < v < TWO53:
            return f'{{ "int", {int(v)} }}'
        if 0 <= v < 2**64:
            return f'{{ "uint", "{int(v).to_bytes(8, "little").hex()}" }}'
        raise ValueError(f"no fixture form for the integer {v}")
    if isinstance(v, float):
        return f'{{ "float", {lua_float(v)} }}'
    if isinstance(v, str):
        return f'{{ "str", {lua_str(v.encode())} }}'
    if isinstance(v, bytes):
        return f'{{ "data", "{v.hex()}" }}'
    if isinstance(v, uuid.UUID):
        return f'{{ "uuid", "{v.bytes.hex()}" }}'
    if isinstance(v, list):
        return "{ " + ", ".join(['"list"'] + [node(x, sized) for x in v]) + " }"
    if isinstance(v, dict):
        pairs = [f"{{ {node(k, sized)}, {node(x, sized)} }}" for k, x in v.items()]
        return "{ " + ", ".join(['"dict"'] + pairs) + " }"
    raise TypeError(type(v))


def plain(v):
    """The Python value of a vector, with Rep expanded."""
    if isinstance(v, Rep):
        return v.value()
    if isinstance(v, list):
        return [plain(x) for x in v]
    if isinstance(v, dict):
        return {plain(k): plain(x) for k, x in v.items()}
    return v


def same(a, b):
    """Equality that also tells str from bytes, bool from int and float from int, and NaN equal to NaN."""
    if type(a) is not type(b) and not (isinstance(a, int) and isinstance(b, int) and not isinstance(a, bool)):
        return False
    if isinstance(a, float):
        return (math.isnan(a) and math.isnan(b)) or (a == b and math.copysign(1, a) == math.copysign(1, b))
    if isinstance(a, list):
        return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b, strict=True))
    if isinstance(a, dict):
        return len(a) == len(b) and all(k in b and same(x, b[k]) for k, x in a.items())
    return a == b


def lua_file(title, lines):
    head = [
        f"-- {title}",
        f"-- Generated by tools/proto/vectors_codec.py from pyatv {PYATV_VERSION} (MIT) itself, run on the VM with",
        "-- `.venv/bin/python -I tools/proto/vectors_codec.py`: regenerate, never edit by hand. Every key, id",
        "-- and value is invented; nothing comes from local/ or a device. That script's docstring says which",
        "-- pyatv function made each byte string; tests/spec/opack_spec.lua's header lists the value forms.",
        "-- luacheck: no max line length",
        "",
    ]
    return "\n".join(head + lines) + "\n"


# --------------------------------------------------------------------------- OPACK


def opack_encode_values():
    golden = {
        "_i": "_systemInfo",
        "_x": 1254122577,
        "_btHP": False,
        "_c": {
            "_pubID": "FF:70:79:61:74:76",
            "_sv": "230.1",
            "_bf": 0,
            "_stA": ["com.example.one", "com.example.two"],
            "_i": "0123456789ab",
            "_clFl": 128,
            "_idsID": "00000000-0000-4000-8000-000000000001",
            "_hkUID": [uuid.UUID("12345678-1234-5678-1234-567812345678")],
            "_sf": 256,
            "model": "iPhone10,6",
            "name": "pyatv",
        },
        "_t": 2,
    }
    return [
        ("true", True),
        ("false", False),
        ("null", None),
        ("integer 0", 0),
        ("integer 15", 15),
        ("integer 39, the last one-byte", 0x27),
        ("integer -1, one byte 0x07", -1),
        ("integer 40, the first 0x30", 0x28),
        ("integer 255", 0xFF),
        ("integer 256", 0x100),
        ("integer 0x1ff", 0x1FF),
        ("integer 0x1234", 0x1234),
        ("integer 65535", 0xFFFF),
        ("integer 65536", 0x10000),
        ("integer 0x1ffffff", 0x1FFFFFF),
        ("integer 2^31", 2**31),
        ("integer 2^32-1, a transaction id's top", 0xFFFFFFFF),
        ("integer 2^32", 2**32),
        ("integer 2^53-1, the last exact one", TWO53 - 1),
        ("integer 2^53, as a big integer", TWO53),
        ("integer 0x1ffffffffffffff, as a big integer", 0x1FFFFFFFFFFFFFF),
        ("the combined sid 5555 << 32 | 123456", 5555 << 32 | 123456),
        ("a combined sid with its top bit set", 0xDEADBEEF << 32 | 0x0001E240),
        ("sized 1 in 1 byte", _sized_int(1, 1)),
        ("sized 1 in 2 bytes", _sized_int(1, 2)),
        ("sized 1 in 4 bytes", _sized_int(1, 4)),
        ("sized 1 in 8 bytes", _sized_int(1, 8)),
        ("float 1.0", 1.0),
        ("float 1000.0", 1000.0),
        ("float -2.5", -2.5),
        ("float 0.1", 0.1),
        ("float 1e300", 1e300),
        ("float, the smallest subnormal", 5e-324),
        ("float, a subnormal", 2.5e-310),
        ("float -0.0", -0.0),
        ("float inf", math.inf),
        ("float -inf", -math.inf),
        ("float nan", math.nan),
        ("uuid", uuid.UUID("12345678-1234-5678-1234-567812345678")),
        ("string empty", ""),
        ("string a", "a"),
        ("string abc", "abc"),
        ("string of 32", "a" * 32),
        ("string of 33", "a" * 33),
        ("string of 255", "b" * 255),
        ("string of 256", "a" * 256),
        ("string with UTF-8 and escapes", 'Grüße "TV"\\\n'),
        ("data empty", b""),
        ("data 1", b"\xac"),
        ("data 3", b"\x12\x34\x56"),
        ("data of 32", b"\xad" * 32),
        ("data of 33", b"\x61" * 33),
        ("data of 256", b"\x61" * 256),
        ("data with zero bytes", b"\x00\x01\x00\xff"),
        ("list empty", []),
        ("list 1, test, false", [1, "test", False]),
        ("list in list", [[True]]),
        ("list of 14", list(range(14))),
        ("list of 15, endless", ["a"] * 15),
        ("list of 16 integers, endless", list(range(16))),
        ("dict empty", {}),
        ("dict with a false key", {"a": 12, False: None}),
        ("dict with a true key", {True: {"a": 2}}),
        ("dict of 15, endless", {chr(x): chr(x + 1) for x in range(97, 127, 2)}),
        ("pointers a a", ["a", "a"]),
        ("pointers foo bar foo bar", ["foo", "bar", "foo", "bar"]),
        ("pointer after a nested dict, pyatv's test", {"a": "b", "c": {"d": "a"}, "d": True}),
        (
            "pointers to integers, floats, data and a uuid",
            [
                40,
                40,
                1000.0,
                1000.0,
                2**32,
                2**32,
                b"xy",
                b"xy",
                uuid.UUID("12345678-1234-5678-1234-567812345678"),
                uuid.UUID("12345678-1234-5678-1234-567812345678"),
            ],
        ),
        ("string and data with the same bytes do not share", ["ab", b"ab", "ab", b"ab"]),
        ("pointers through 0xc1 and 0xc2, pyatv's test", [chr(x).encode() for x in range(257)] * 2),
        ("a _systemInfo shaped like pyatv's golden test", golden),
    ]


def opack_long_values():
    return [
        ("string of 65535", Rep("a", 65535)),
        ("string of 65536", Rep("a", 65536)),
        ("data of 65535", Rep(b"\x61", 65535)),
        ("data of 65536", Rep(b"\x61", 65536)),
    ]


def opack_decode_bytes():
    """Bytes as a sender may write them, which pyatv's decoder reads (research §3.1 and §3.2, pyatv's tests)."""
    cases = [
        ("float32 1.0", "350000803f"),
        ("float32 -0.15625", "35000020be"),
        ("float32, a subnormal", "3501000000"),
        ("absolute time, read as an integer", "060100000000000000"),
        ("integer 1 in 2 bytes", "310100"),
        ("integer 0x1ffffffffffffff", "33ffffffffffffff01"),
        ("integer 16 bytes", "34" + (5).to_bytes(16, "little").hex()),
        ("string with a 2-byte length", "620300666f6f"),
        ("string with a 3-byte length", "63030000666f6f"),
        ("string with a 4-byte length", "6403000000666f6f"),
        ("data with a 2-byte length", "920200aabb"),
        ("data with a 4-byte length", "9302000000aabb"),
        ("data with an 8-byte length", "940200000000000000aabb"),
        ("endless list with pointers", "df4161" + "a0" * 15 + "03"),
        ("two endless lists", "d2" + "df4161" + "a0" * 15 + "03" + "df4162" + "a1" * 15 + "03"),
        ("endless list of one", "df416103"),
        ("endless dict", "ef4161416203"),
        ("endless dict in a list", "d2ef416102034162"),
        ("pointer 0xc1", "df30013002c10103"),
        ("pointer 0xc2", "df30013002c2010003"),
        ("pointer 0xc3", "df30013002c301000003"),
        ("pointer 0xc4", "df30013002c40100000003"),
        ("a 0x30 integer enters the table", "d33005a0a0"),
        ("an equal value enters the table once", "d4" + "3028" + "312800" + "3005" + "a1"),
        ("keys and values share the table", "e3416102416244746573744163a2"),
        ("dict keys of several types", "e3" + "09" + "4161" + "02" + "310101" + "71ff" + "04"),
    ]
    cases += [(name, h) for name, h in RESEARCH_REPLIES.items()]
    cases += [(name, h) for name, _, h in ENCODER_FIXES]
    return cases


def build_opack(messages):
    lines = ["return {", "\t-- value → pyatv's opack.pack(value)", "\tencode = {"]
    for name, value in opack_encode_values():
        packed = opack.pack(value)
        if name in PYATV_CANNOT_READ:
            try:
                opack.unpack(packed)
            except TypeError:
                pass
            else:
                raise SystemExit(f"pyatv now reads {name!r}: move it out of PYATV_CANNOT_READ")
        else:
            back, rest = opack.unpack(packed)
            if rest or not same(back, value):
                raise SystemExit(f"pyatv does not read back its own packing of {name!r}: not a vector")
        lines.append(
            f'\t\t{{ name = {lua_str(name.encode())}, value = {node(value, sized=True)}, hex = "{packed.hex()}" }},'
        )
    lines.append("\t},")
    lines.append("\t-- long values: pyatv's opack.pack(value) is head followed by the value's own bytes")
    lines.append("\tlong = {")
    for name, rep in opack_long_values():
        raw = rep.value()
        packed = opack.pack(raw)
        body = raw.encode() if isinstance(raw, str) else raw
        if not packed.endswith(body):
            raise SystemExit(f"unexpected packing of {name!r}")
        head = packed[: len(packed) - len(body)]
        lines.append(f'\t\t{{ name = {lua_str(name.encode())}, value = {node(rep)}, head = "{head.hex()}" }},')
    lines.append("\t},")
    lines.append("\t-- bytes → pyatv's opack.unpack(bytes)")
    lines.append("\tdecode = {")
    for name, h in opack_decode_bytes():
        value, rest = opack.unpack(bytes.fromhex(h))
        if rest:
            raise SystemExit(f"bytes left over decoding {name!r}")
        lines.append(f'\t\t{{ name = {lua_str(name.encode())}, hex = "{h}", value = {node(value)} }},')
    lines.append("\t},")
    lines.append(
        "\t-- value → the bytes atv/opack.lua writes where pyatv's encoder errs; pyatv's decoder reads them back"
    )
    lines.append("\tencoder_fixes = {")
    for name, value, h in ENCODER_FIXES:
        back, rest = opack.unpack(bytes.fromhex(h))
        if rest or not same(back, value):
            raise SystemExit(f"pyatv's decoder does not read {name!r} back")
        if opack.pack(value).hex() == h:
            raise SystemExit(f"{name!r} is no longer a case where pyatv's encoder errs")
        lines.append(f'\t\t{{ name = {lua_str(name.encode())}, value = {node(value)}, hex = "{h}" }},')
    lines.append("\t},")
    lines.append("\t-- every message of research §3.4 and the pairing frames: pyatv's dict (keys in its order), the")
    lines.append("\t-- OPACK payload and the plaintext frame pyatv wrote; dir is out (client → box) or in")
    lines.append("\tmessages = {")
    for m in messages:
        fields = [
            f"name = {lua_str(m['name'].encode())}",
            f'dir = "{m["dir"]}"',
            f"type = {m['type']}",
            f"value = {node(m['value'])}",
            f'opack = "{m["opack"].hex()}"',
            f'frame = "{m["frame"].hex()}"',
        ]
        if "tlv" in m:
            fields.append("tlv = { " + ", ".join(f'{{ {int(t)}, "{v.hex()}" }}' for t, v in m["tlv"]) + " }")
        lines.append("\t\t{ " + ", ".join(fields) + " },")
    lines.append("\t},")
    lines.append("}")
    return lua_file("OPACK vectors for tests/spec/opack_spec.lua (and the frames of tests/spec/frame_spec.lua).", lines)


# --------------------------------------------------------------------------- TLV8


def tlv8_encode_items():
    name_opack = opack.pack({"name": "Control4"})
    return [
        ("pair-setup M1: Method, SeqNo", [(TlvValue.Method, b"\x00"), (TlvValue.SeqNo, b"\x01")]),
        ("one value of 255 bytes", [(TlvValue.PublicKey, pattern(255, 1))]),
        ("256 bytes in two fragments, pyatv's test", [(TlvValue.Salt, pattern(256, 2))]),
        ("510 bytes in two full fragments", [(TlvValue.Certificate, pattern(510, 3))]),
        ("511 bytes in three fragments", [(TlvValue.Certificate, pattern(511, 4))]),
        ("765 bytes in three full fragments", [(TlvValue.EncryptedData, pattern(765, 5))]),
        (
            "pair-setup M3: SeqNo, PublicKey of 384, Proof of 64",
            [(TlvValue.SeqNo, b"\x03"), (TlvValue.PublicKey, pattern(384, 6)), (TlvValue.Proof, pattern(64, 7))],
        ),
        (
            "pair-setup M5 inner: Identifier, PublicKey, Signature, Name as OPACK",
            [
                (TlvValue.Identifier, CLIENT_ID),
                (TlvValue.PublicKey, pattern(32, 8)),
                (TlvValue.Signature, pattern(64, 9)),
                (TlvValue.Name, name_opack),
            ],
        ),
        ("pair-verify M1: SeqNo, PublicKey", [(TlvValue.SeqNo, b"\x01"), (TlvValue.PublicKey, bytes(range(32)))]),
        ("a high type", [(0xFF, b"\x01\x02"), (0x1B, b"\x01")]),
    ]


def tlv8_decode_bytes():
    m2 = write_tlv(
        {TlvValue.SeqNo: b"\x02", TlvValue.Salt: pattern(16, 10), TlvValue.PublicKey: pattern(384, 11), 0x1B: b"\x01"}
    )
    return [
        ("pair-setup M2 with the unexplained 0x1b", m2.hex()),
        ("pair-setup M4 error Authentication", "060104070102"),
        ("pair-setup M4 BackOff", "06010407010308023c00"),
        ("a repeat that is not consecutive is joined too", "0102aabb0201cc0101dd"),
        ("an empty item", "0100" + "060102"),
        ("nothing", ""),
    ]


def tlv_map(m):
    return "{ " + " ".join(f'[{int(t)}] = "{v.hex()}",' for t, v in sorted(m.items())) + " }"


def build_tlv8():
    lines = ["return {", "\t-- items → pyatv's write_tlv(dict(items))", "\tencode = {"]
    for name, items in tlv8_encode_items():
        h = write_tlv(dict(items)).hex()
        back = read_tlv(bytes.fromhex(h))
        if back != {int(t): v for t, v in items}:
            raise SystemExit(f"pyatv does not read back {name!r}")
        its = ", ".join(f'{{ {int(t)}, "{v.hex()}" }}' for t, v in items)
        lines.append(f'\t\t{{ name = {lua_str(name.encode())}, items = {{ {its} }}, hex = "{h}" }},')
    lines.append("\t},")
    lines.append("\t-- bytes → pyatv's read_tlv(bytes)")
    lines.append("\tdecode = {")
    for name, h in tlv8_decode_bytes():
        m = read_tlv(bytes.fromhex(h))
        lines.append(f'\t\t{{ name = {lua_str(name.encode())}, hex = "{h}", map = {tlv_map(m)} }},')
    lines.append("\t},")
    lines.append("}")
    return lua_file("TLV8 vectors for tests/spec/tlv8_spec.lua.", lines)


# --------------------------------------------------------------------------- Companion stack


class Wire:
    """An asyncio transport stand-in: records what a connection writes and hands it to the far end."""

    def __init__(self, loop):
        self.loop = loop
        self.far = None
        self.written = []

    def write(self, data):
        self.written.append(bytes(data))
        if self.far is not None:
            self.loop.call_soon(self.far.data_received, bytes(data))

    def close(self):
        pass


class Box:
    """The Apple TV's side: a CompanionConnection that answers requests with the shapes of research §3.4."""

    def __init__(self, loop):
        self.conn = CompanionConnection(loop, "10.0.2.180", 49153)
        self.conn.set_listener(self)
        self.requests = []
        self.answers = {"_sessionStart": {"_sid": 5555}, "FetchAttentionState": {"state": 3}}

    def frame_received(self, frame_type, data):
        message, _ = opack.unpack(data)
        self.requests.append((frame_type, message))
        if frame_type == FrameType.E_OPACK and message.get("_t") == 2:
            reply = {"_c": self.answers.get(message["_i"], {}), "_t": 3, "_x": message["_x"]}
            self.conn.send(FrameType.E_OPACK, opack.pack(reply))


class Recorder:
    """A connection listener that keeps what pyatv's data_received delivered."""

    def __init__(self):
        self.frames = []

    def frame_received(self, frame_type, data):
        self.frames.append((frame_type, data))


def pair(loop):
    """A client connection and a Box, wired to each other."""
    client = CompanionConnection(loop, "10.0.2.180", 49153)
    box = Box(loop)
    client.transport, box.conn.transport = Wire(loop), Wire(loop)
    client.transport.far, box.conn.transport.far = box.conn, client
    return client, box


def fake_core(loop):
    info = types.SimpleNamespace(rp_id="0123456789ab", device_id="FF:70:79:61:74:76", model="iPhone10,6", name="pyatv")
    return types.SimpleNamespace(
        loop=loop, service=types.SimpleNamespace(credentials=CREDENTIALS), settings=types.SimpleNamespace(info=info)
    )


def run(loop, coro):
    loop.run_until_complete(coro)
    loop.run_until_complete(asyncio.sleep(0.01))


def session_messages(loop):
    """Every message of research §3.4, made by CompanionAPI in the order of that table (so the xids match)."""
    client, box = pair(loop)
    protocol = CompanionProtocol(client, None, None)
    protocol._xid = 0x1234
    api = CompanionAPI(fake_core(loop))
    api._protocol = protocol
    protocol.listener = api
    companion_api.randint = lambda a, b: 0x0001E240  # the local sid of research §3.4

    steps = [
        ("FetchAttentionState", api.fetch_attention_state),
        ("_interest SystemStatus", lambda: api.subscribe_event("SystemStatus")),
        ("_interest TVSystemStatus", lambda: api.subscribe_event("TVSystemStatus")),
        ("_interest _iMC", lambda: api.subscribe_event("_iMC")),
        ("_hidC Wake release", lambda: api.hid_command(False, HidCommand.Wake)),
        ("_hidC Sleep release", lambda: api.hid_command(False, HidCommand.Sleep)),
        ("_hidC Wake press", lambda: api.hid_command(True, HidCommand.Wake)),
        ("_sessionStart", api._session_start),
        ("TVRCSessionStart", api._tv_rc_session_start),
        ("_touchStart", api._touch_start),
        ("_tiStart", api._text_input_start),
        ("_systemInfo", api.system_info),
        ("_sessionStop", api._session_stop),
        ("_interest deregister SystemStatus", lambda: api.unsubscribe_event("SystemStatus")),
        ("_touchStop", api._touch_stop),
        ("_tiStop", api._text_input_stop),
    ]
    out = []
    for name, step in steps:
        before_out, before_in = len(client.transport.written), len(box.conn.transport.written)
        run(loop, step())
        sent = client.transport.written[before_out:]
        if len(sent) != 1:
            raise SystemExit(f"{name}: pyatv wrote {len(sent)} frames")
        out.append(message_record(name, "out", sent[0]))
        for i, reply in enumerate(box.conn.transport.written[before_in:]):
            out.append(message_record(f"{name} response" + (f" {i + 1}" if i else ""), "in", reply))

    pushes = [
        (
            "event SystemStatus 1, the docs' key order",
            {"_i": "SystemStatus", "_x": 798413326, "_c": {"state": 1}, "_t": 1},
        ),
        ("event SystemStatus 2", {"_i": "SystemStatus", "_x": 1234, "_t": 1, "_c": {"state": 2}}),
        ("event TVSystemStatus 3", {"_i": "TVSystemStatus", "_x": 1235, "_t": 1, "_c": {"state": 3}}),
        ("event TVSystemStatus 4", {"_i": "TVSystemStatus", "_x": 1236, "_t": 1, "_c": {"state": 4}}),
        ("event _iMC", {"_i": "_iMC", "_x": 1237, "_t": 1, "_c": {"_mcF": 0x1A00}}),
        (
            "error No request handler, pyatv's fake device",
            {
                "_i": "FetchAttentionState",
                "_x": 0x1241,
                "_t": 3,
                "_ec": 58822,
                "_ed": "RPErrorDomain",
                "_em": "No request handler",
            },
        ),
        (
            "_systemInfo response",
            {
                "_c": {"_msSt": 1, "_pubID": "00:00:5E:00:53:A1", "model": "AppleTV6,2", "name": "Apple TV"},
                "_t": 3,
                "_x": 0x1242,
            },
        ),
        ("request from the box, never answered", {"_i": "_ping", "_x": 9, "_t": 2, "_c": {}}),
    ]
    for name, message in pushes:
        before = len(box.conn.transport.written)
        box.conn.send(FrameType.E_OPACK, opack.pack(message))
        out.append(message_record(name, "in", box.conn.transport.written[before]))
    run(loop, asyncio.sleep(0))
    return out


def message_record(name, direction, frame, tlv=None):
    payload = frame[4:]
    value, rest = opack.unpack(payload)
    if rest:
        raise SystemExit(f"{name}: bytes after the OPACK value")
    record = {"name": name, "dir": direction, "type": frame[0], "value": value, "opack": payload, "frame": frame}
    if tlv is not None:
        record["tlv"] = tlv
    return record


def pairing_messages(loop):
    """The pairing frames, built as protocols/companion/auth.py builds them, framed by pyatv, with invented contents."""
    out = []

    def client_frames(xid, frames):
        client, box = pair(loop)
        protocol = CompanionProtocol(client, None, None)
        protocol._xid = xid
        for name, frame_type, items, extra in frames:
            tlv = write_tlv(dict(items))
            before = len(client.transport.written)
            protocol.send_opack(frame_type, {"_pd": tlv, **extra})
            out.append(message_record(name, "out", client.transport.written[before], items))
        run(loop, asyncio.sleep(0))

    def box_frames(frames):
        _, box = pair(loop)
        for name, frame_type, items in frames:
            before = len(box.conn.transport.written)
            box.conn.send(frame_type, opack.pack({"_pd": write_tlv(dict(items))}))
            out.append(message_record(name, "in", box.conn.transport.written[before], items))

    # CompanionPairSetupProcedure.start_pairing / finish_pairing (M1, M3, M5) and its server's answers (M2, M4, M6).
    client_frames(
        0x0100,
        [
            ("PS M1", FrameType.PS_Start, [(TlvValue.Method, b"\x00"), (TlvValue.SeqNo, b"\x01")], {"_pwTy": 1}),
            (
                "PS M3",
                FrameType.PS_Next,
                [(TlvValue.SeqNo, b"\x03"), (TlvValue.PublicKey, pattern(384, 20)), (TlvValue.Proof, pattern(64, 21))],
                {"_pwTy": 1},
            ),
            (
                "PS M5",
                FrameType.PS_Next,
                [(TlvValue.SeqNo, b"\x05"), (TlvValue.EncryptedData, pattern(154, 22))],
                {"_pwTy": 1},
            ),
        ],
    )
    box_frames(
        [
            (
                "PS M2",
                FrameType.PS_Next,
                [
                    (TlvValue.SeqNo, b"\x02"),
                    (TlvValue.Salt, pattern(16, 23)),
                    (TlvValue.PublicKey, pattern(384, 24)),
                    (0x1B, b"\x01"),
                ],
            ),
            ("PS M4", FrameType.PS_Next, [(TlvValue.SeqNo, b"\x04"), (TlvValue.Proof, pattern(64, 25))]),
            ("PS M4 error Authentication", FrameType.PS_Next, [(TlvValue.SeqNo, b"\x04"), (TlvValue.Error, b"\x02")]),
            (
                "PS M4 error BackOff",
                FrameType.PS_Next,
                [(TlvValue.SeqNo, b"\x04"), (TlvValue.Error, b"\x03"), (TlvValue.BackOff, b"\x3c\x00")],
            ),
            ("PS M6", FrameType.PS_Next, [(TlvValue.SeqNo, b"\x06"), (TlvValue.EncryptedData, pattern(154, 26))]),
        ]
    )
    # CompanionPairVerifyProcedure.verify_credentials (M1, M3) and the answers (M2, M4).
    client_frames(
        0x0100,
        [
            (
                "PV M1",
                FrameType.PV_Start,
                [(TlvValue.SeqNo, b"\x01"), (TlvValue.PublicKey, bytes(range(32)))],
                {"_auTy": 4},
            ),
            ("PV M3", FrameType.PV_Next, [(TlvValue.SeqNo, b"\x03"), (TlvValue.EncryptedData, pattern(120, 27))], {}),
        ],
    )
    box_frames(
        [
            (
                "PV M2",
                FrameType.PV_Next,
                [
                    (TlvValue.SeqNo, b"\x02"),
                    (TlvValue.PublicKey, pattern(32, 28)),
                    (TlvValue.EncryptedData, pattern(120, 29)),
                ],
            ),
            ("PV M4", FrameType.PV_Next, [(TlvValue.SeqNo, b"\x04")]),
            ("PV M4 error Authentication", FrameType.PV_Next, [(TlvValue.SeqNo, b"\x04"), (TlvValue.Error, b"\x02")]),
        ]
    )
    return out


def sealed_frames(loop):
    """Frames sealed and opened by pyatv's CompanionConnection with 12-byte nonces (research §2.3)."""
    client, box = pair(loop)
    recorder, box_recorder = Recorder(), Recorder()
    client.set_listener(recorder)
    box.conn.set_listener(box_recorder)
    client.enable_encryption(CLIENT_TO_BOX, BOX_TO_CLIENT)
    box.conn.enable_encryption(BOX_TO_CLIENT, CLIENT_TO_BOX)

    fetch = opack.pack({"_i": "FetchAttentionState", "_t": 2, "_c": {}, "_x": 0x1234})
    hid = opack.pack({"_i": "_hidC", "_t": 2, "_c": {"_hBtS": 2, "_hidC": 13}, "_x": 0x1235})
    outgoing = [
        ("FetchAttentionState c=0", FrameType.E_OPACK, fetch),
        ("FetchAttentionState again c=1", FrameType.E_OPACK, fetch),
        ("an empty frame takes no counter", FrameType.E_OPACK, b""),
        ("_hidC Wake c=2", FrameType.E_OPACK, hid),
        ("a NoOp with a payload takes a counter c=3", FrameType.NoOp, b"\x00"),
    ]
    incoming = [
        (
            "SystemStatus 1 c=0",
            FrameType.E_OPACK,
            opack.pack({"_i": "SystemStatus", "_x": 798413326, "_c": {"state": 1}, "_t": 1}),
        ),
        ("an empty NoOp takes no counter", FrameType.NoOp, b""),
        (
            "TVSystemStatus 3 c=1",
            FrameType.E_OPACK,
            opack.pack({"_i": "TVSystemStatus", "_x": 1235, "_t": 1, "_c": {"state": 3}}),
        ),
        ("response c=2", FrameType.E_OPACK, opack.pack({"_c": {}, "_t": 3, "_x": 0x1234})),
        ("an unknown frame type still takes a counter c=3", UNKNOWN_TYPE, opack.pack({"x": 1})),
        ("response c=4", FrameType.E_OPACK, opack.pack({"_c": {"state": 3}, "_t": 3, "_x": 0x1235})),
    ]

    def seal(conn, frames):
        records = []
        for name, frame_type, data in frames:
            nonce = conn._chacha.out_nonce if data else b""
            before = len(conn.transport.written)
            conn.send(frame_type, data)
            wire = conn.transport.written[before]
            records.append({"name": name, "type": frame_type.value, "plain": data, "nonce": nonce, "wire": wire})
        return records

    out = seal(client, outgoing)
    inc = seal(box.conn, incoming)
    run(loop, asyncio.sleep(0))
    # pyatv's data_received opens every frame before it looks at the type, and drops one of a type it does not know.
    if [data for _, data in box_recorder.frames] != [r["plain"] for r in out]:
        raise SystemExit("pyatv's box did not open the client's sealed frames back to their plaintexts")
    if [data for _, data in recorder.frames] != [r["plain"] for r in inc if r["type"] != UNKNOWN_TYPE.value]:
        raise SystemExit("pyatv's client did not open the box's sealed frames back to their plaintexts")
    return out, inc


def plain_frames(loop):
    client, _ = pair(loop)
    client.transport.far = None
    cases = [
        ("NoOp, empty", FrameType.NoOp, b""),
        ("PS_Start, one byte", FrameType.PS_Start, b"\xe0"),
        ("E_OPACK, 255 bytes", FrameType.E_OPACK, pattern(255, 30)),
        ("E_OPACK, 256 bytes", FrameType.E_OPACK, pattern(256, 31)),
        ("SessionData, type 0x12", FrameType.SessionData, b"\x01\x02"),
    ]
    out = []
    for name, frame_type, data in cases:
        before = len(client.transport.written)
        client.send(frame_type, data)
        out.append((name, frame_type.value, data, client.transport.written[before]))
    before = len(client.transport.written)
    big = b"\xab" * 0x0102AB
    client.send(FrameType.E_OPACK, big)
    head = client.transport.written[before][:4]
    return out, head, len(big)


def build_frames(loop):
    plain, big_head, big_len = plain_frames(loop)
    outgoing, incoming = sealed_frames(loop)
    lines = ["return {", "\t-- (type, payload) → pyatv's CompanionConnection.send, no encryption", "\tplain = {"]
    for name, frame_type, data, wire in plain:
        lines.append(
            f'\t\t{{ name = {lua_str(name.encode())}, type = {frame_type}, payload = "{data.hex()}", '
            f'wire = "{wire.hex()}" }},'
        )
    lines.append("\t},")
    lines.append(f"\t-- a payload of {big_len} bytes of 0xab: pyatv's header for it")
    lines.append(f'\tlong = {{ type = 8, byte = 171, length = {big_len}, header = "{big_head.hex()}" }},')
    lines.append("\t-- a session: pyatv's CompanionConnection after enable_encryption(client_to_box, box_to_client)")
    lines.append("\t-- on the client and the reverse on the box; nonce is the one pyatv used (empty: none)")
    lines.append("\tsession = {")
    lines.append(f'\t\tclient_to_box = "{CLIENT_TO_BOX.hex()}",')
    lines.append(f'\t\tbox_to_client = "{BOX_TO_CLIENT.hex()}",')
    for label, records in (("outgoing", outgoing), ("incoming", incoming)):
        lines.append(f"\t\t{label} = {{")
        for r in records:
            lines.append(
                f'\t\t\t{{ name = {lua_str(r["name"].encode())}, type = {r["type"]}, plain = "{r["plain"].hex()}", '
                f'nonce = "{r["nonce"].hex()}", wire = "{r["wire"].hex()}" }},'
            )
        lines.append("\t\t},")
    lines.append("\t},")
    lines.append("}")
    checks = {
        "sealed FetchAttentionState c=0": outgoing[0]["wire"],
        "sealed FetchAttentionState c=1": outgoing[1]["wire"],
        "sealed SystemStatus 1 c=0": incoming[0]["wire"],
    }
    return lua_file("Companion frame vectors for tests/spec/frame_spec.lua.", lines), checks


# --------------------------------------------------------------------------- main


def check_research(messages, sealed):
    by_name = {m["name"]: m["frame"] for m in messages}
    for name, h in RESEARCH.items():
        got = sealed.get(name, by_name.get(name))
        if got is None:
            raise SystemExit(f"no generated frame named {name!r}")
        if got.hex() != h:
            raise SystemExit(f"{name}: pyatv wrote {got.hex()}, the research note says {h}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="compare with the files on disk instead of writing")
    args = parser.parse_args()

    logging.disable(logging.CRITICAL)  # pyatv logs the frames it is made to drop
    loop = asyncio.new_event_loop()
    asyncio.set_event_loop(loop)
    try:
        messages = session_messages(loop) + pairing_messages(loop)
        frames_text, sealed = build_frames(loop)
    finally:
        loop.close()
    check_research(messages, sealed)

    files = {
        FIXTURES / "opack_vectors.lua": build_opack(messages),
        FIXTURES / "tlv8_vectors.lua": build_tlv8(),
        FIXTURES / "frame_vectors.lua": frames_text,
    }
    stale = []
    for path, text in files.items():
        if args.check:
            if not path.exists() or path.read_text() != text:
                stale.append(path)
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
            print(f"wrote {path.relative_to(ROOT)}")
    if stale:
        for path in stale:
            print(f"{path.relative_to(ROOT)} differs from what pyatv {PYATV_VERSION} generates")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
