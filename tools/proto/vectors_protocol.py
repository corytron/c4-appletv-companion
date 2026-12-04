"""VM only: generate the pair-setup, pair-verify and session test vectors for the Lua specs.

    .venv/bin/python -I tools/proto/vectors_protocol.py [--out-dir tests/fixtures]

Writes tests/fixtures/pairing_vectors.lua and tests/fixtures/companion_vectors.lua (Lua tables of hex
strings) for tests/spec/pairing_spec.lua, tests/spec/companion_spec.lua and tests/helpers/fake_atv.lua
(docs/v1-design.md, section 3.3). Nothing here touches the network or the house: every key is invented
(seeds of one repeated byte, docs/research/companion-protocol.md section 6.4), every identifier is a
placeholder of docs/scaffold-design.md section 2, and the output is the same on every run.

How the vectors are made. The client side runs pyatv 0.18.0's own code (MIT; the .venv copy, never
vendored): pyatv.auth.hap_srp.SRPAuthHandler (initialize, verify1, verify2, step1 to step4) with
os.urandom replaced by the fixed seeds, pyatv.support.opack for every payload, pyatv.auth.hap_tlv8 for
every TLV and pyatv.support.chacha20 for every encryption, so the bytes are the ones pyatv would put on
the wire. Message contents and order follow pyatv's CompanionAPI.connect and CompanionPower.initialize
(local/ref/pyatv/pyatv/protocols/companion/api.py and __init__.py); auth frames take an _x from the same
counter (protocol.py send_opack). The Apple TV side mirrors pyatv's server model
(pyatv/protocols/companion/server_auth.py and tests/fake_device/companion.py) with its own invented
keys: a separate X25519 key (22 x 32) and Ed25519 seed (44 x 32) instead of the fake device's shared
PRIVATE_KEY, so the published values of section 6.4 come out again, which the script asserts.

This script is never imported by CI and needs pyatv and srptools<2 (tools/proto/requirements.txt).
"""

import argparse
import hashlib
import os
import struct
import sys
from contextlib import contextmanager

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from pyatv.auth import hap_srp
from pyatv.auth.hap_pairing import HapCredentials
from pyatv.auth.hap_srp import SRPAuthHandler, hkdf_expand
from pyatv.auth.hap_tlv8 import ErrorCode, TlvValue, read_tlv, write_tlv
from pyatv.support import chacha20, opack
from srptools import SRPContext, SRPServerSession, constants

# Invented material (docs/research/companion-protocol.md section 6.4; .gitleaks.toml allows these).
CLIENT_EPH = bytes([0x11]) * 32  # our X25519 ephemeral private key for pair-verify
BOX_EPH = bytes([0x22]) * 32  # the box's X25519 ephemeral private key
CLIENT_SEED = bytes([0x33]) * 32  # our Ed25519 long-term seed (and pyatv's SRP private a)
BOX_SEED = bytes([0x44]) * 32  # the box's Ed25519 long-term seed
OTHER_SEED = bytes([0x55]) * 32  # a stranger's Ed25519 seed (bad-signature case)
ATV_ID = b"00000000-0000-4000-8000-0000000000AA"
OTHER_ATV_ID = b"00000000-0000-4000-8000-0000000000AB"
CLIENT_ID = b"00000000-0000-4000-8000-000000000001"
PIN = "1234"
NAME = "Control4 Companion"
RP_ID = "00005e0053a1"  # the _i of _systemInfo; as a MAC it is the documented placeholder
PUB_ID = "00:00:5E:00:53:A1"
XID0 = 0x1234
LOCAL_SID = 0x0001E240
REMOTE_SID = 5555  # what pyatv's fake device answers to _sessionStart

# Section 6.4's published results, asserted so a change in pyatv or here is caught.
PUBLISHED = {
    "client_eph_pub": "7b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13",
    "box_eph_pub": "0faa684ed28867b97f4a6a2dee5df8ce974e76b7018e3f22a1c4cf2678570f20",
    "shared": "9e004098efc091d4ec2663b4e9f5cfd4d7064571690b4bea97ab146ab9f35056",
    "pv_derived": "1629fe1ca955c6333ffcf020cfdfd64e51dd42dfdc22c5801a0e700eabb0566c",
    "client_encrypt": "c9cb850031c1b0a4b20c44cf724478c78b34011fd99b77c5dc674dc8dca0b8b9",
    "server_encrypt": "5c018d30cbfb30859a8c94e7decce9efc96948c82db2bcc64dfe7982dbcc3b42",
}

PS_START, PS_NEXT, PV_START, PV_NEXT, E_OPACK = 0x03, 0x04, 0x05, 0x06, 0x08


@contextmanager
def fixed_urandom(*values):
    """Make os.urandom hand out the given byte strings in order (pyatv's SRPAuthHandler.initialize)."""
    queue = list(values)
    real = hap_srp.os.urandom

    def fake(n):
        value = queue.pop(0)
        assert len(value) == n, (len(value), n)
        return value

    hap_srp.os.urandom = fake
    try:
        yield
    finally:
        hap_srp.os.urandom = real
    assert not queue, "unused random values"


def raw_public(private_key):
    return private_key.public_key().public_bytes(
        encoding=serialization.Encoding.Raw, format=serialization.PublicFormat.Raw
    )


def frame(frame_type, payload):
    return bytes([frame_type]) + len(payload).to_bytes(3, "big") + payload


def checked_pack(value):
    """opack.pack, refusing a payload pyatv's own decoder would read back differently (research 3.2)."""
    packed = opack.pack(value)
    back, rest = opack.unpack(packed)
    assert rest == b"" and back == value, (value, back)
    return packed


class Session:
    """The encrypted E_OPACK stream of one direction, as pyatv's CompanionConnection.send writes it."""

    def __init__(self, key):
        self.cipher = chacha20.Chacha20Cipher(key, key, nonce_length=12)

    def seal(self, payload):
        header = bytes([E_OPACK]) + (len(payload) + 16).to_bytes(3, "big")
        return header + self.cipher.encrypt(payload, aad=header)


def verify_vectors():
    """Pair-verify M1 to M4, from pyatv's client code against the invented box."""
    v = {}
    client = SRPAuthHandler()
    with fixed_urandom(CLIENT_SEED, CLIENT_EPH):
        _, client_eph_pub = client.initialize()
    box_eph = X25519PrivateKey.from_private_bytes(BOX_EPH)
    box_eph_pub = raw_public(box_eph)
    box_sign = Ed25519PrivateKey.from_private_bytes(BOX_SEED)
    box_ltpk = raw_public(box_sign)
    client_ltpk = raw_public(Ed25519PrivateKey.from_private_bytes(CLIENT_SEED))

    m1 = {"_pd": write_tlv({TlvValue.SeqNo: b"\x01", TlvValue.PublicKey: client_eph_pub}), "_auTy": 4, "_x": XID0}

    shared = box_eph.exchange(X25519PublicKey.from_public_bytes(client_eph_pub))
    pv_key = hkdf_expand("Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info", shared)

    def box_m2(identifier=ATV_ID, signer=box_sign, corrupt=False):
        signature = signer.sign(box_eph_pub + identifier + client_eph_pub)
        inner = write_tlv({TlvValue.Identifier: identifier, TlvValue.Signature: signature})
        sealed = chacha20.Chacha20Cipher8byteNonce(pv_key, pv_key).encrypt(inner, nonce=b"PV-Msg02")
        if corrupt:
            sealed = sealed[:-1] + bytes([sealed[-1] ^ 0x01])
        tlv = write_tlv({TlvValue.SeqNo: b"\x02", TlvValue.PublicKey: box_eph_pub, TlvValue.EncryptedData: sealed})
        return {"_pd": tlv}, sealed

    m2, m2_sealed = box_m2()
    creds = HapCredentials(box_ltpk, CLIENT_SEED, ATV_ID, CLIENT_ID)
    m3_sealed = client.verify1(creds, box_eph_pub, m2_sealed)
    m3 = {"_pd": write_tlv({TlvValue.SeqNo: b"\x03", TlvValue.EncryptedData: m3_sealed}), "_x": XID0 + 1}
    m4 = {"_pd": write_tlv({TlvValue.SeqNo: b"\x04"})}
    client_encrypt, server_encrypt = client.verify2("", "ClientEncrypt-main", "ServerEncrypt-main")

    # The box's view of M3: decrypt it and check our signature, as an accessory would.
    inner3 = read_tlv(chacha20.Chacha20Cipher8byteNonce(pv_key, pv_key).decrypt(m3_sealed, nonce=b"PV-Msg03"))
    assert inner3[TlvValue.Identifier] == CLIENT_ID
    Ed25519PrivateKey.from_private_bytes(CLIENT_SEED).public_key().verify(
        inner3[TlvValue.Signature], client_eph_pub + CLIENT_ID + box_eph_pub
    )

    got = {
        "client_eph_pub": client_eph_pub.hex(),
        "box_eph_pub": box_eph_pub.hex(),
        "shared": shared.hex(),
        "pv_derived": pv_key.hex(),
        "client_encrypt": client_encrypt.hex(),
        "server_encrypt": server_encrypt.hex(),
    }
    assert got == PUBLISHED, got

    v["client_eph_private"] = CLIENT_EPH.hex()
    v["box_eph_private"] = BOX_EPH.hex()
    v.update(got)
    v["client_sign"] = CLIENT_SEED.hex()
    v["client_public"] = client_ltpk.hex()
    v["box_sign"] = BOX_SEED.hex()
    v["box_public"] = box_ltpk.hex()
    v["atv_identity"] = ATV_ID.decode()
    v["client_identity"] = CLIENT_ID.decode()
    v["xid"] = XID0
    v["m1_tlv"] = m1["_pd"].hex()
    v["m1_opack"] = checked_pack(m1).hex()
    v["m1_frame"] = frame(PV_START, checked_pack(m1)).hex()
    v["m2_sealed"] = m2_sealed.hex()
    v["m2_opack"] = checked_pack(m2).hex()
    v["m3_sealed"] = m3_sealed.hex()
    v["m3_tlv"] = m3["_pd"].hex()
    v["m3_opack"] = checked_pack(m3).hex()
    v["m3_frame"] = frame(PV_NEXT, checked_pack(m3)).hex()
    v["m4_opack"] = checked_pack(m4).hex()
    # The cases pair-verify must refuse (research 6.2 and 8.2).
    v["m2_error_opack"] = checked_pack(
        {"_pd": write_tlv({TlvValue.SeqNo: b"\x02", TlvValue.Error: bytes([ErrorCode.Authentication])})}
    ).hex()
    v["m4_error_opack"] = checked_pack(
        {"_pd": write_tlv({TlvValue.SeqNo: b"\x04", TlvValue.Error: bytes([ErrorCode.Authentication])})}
    ).hex()
    v["m2_other_identity_opack"] = checked_pack(box_m2(identifier=OTHER_ATV_ID)[0]).hex()
    v["m2_bad_signature_opack"] = checked_pack(box_m2(signer=Ed25519PrivateKey.from_private_bytes(OTHER_SEED))[0]).hex()
    v["m2_corrupt_opack"] = checked_pack(box_m2(corrupt=True)[0]).hex()
    return v


def top_byte_set(value):
    return value.bit_length() > 3064


def setup_vectors():
    """Pair-setup M1 to M6, from pyatv's client code (srptools inside) against an invented SRP server."""
    v = {}
    prime = constants.PRIME_3072
    gen = constants.PRIME_3072_GEN
    # A salt and a server private value that give B, A and S a non-zero top byte (research 5.2, the
    # leading-zero rule), so every convention for hashing them agrees. pyatv's a is the hex of our
    # Ed25519 seed (hap_srp.py step1), which is fixed.
    a = int.from_bytes(CLIENT_SEED, "big")
    chosen = None
    for b_byte in range(0x66, 0x100, 0x11):
        b_private = bytes([b_byte]) * 32
        salt = bytes([0xA5]) * 16
        ctx = SRPContext("Pair-Setup", PIN, prime=prime, generator=gen, hash_func=hashlib.sha512, bits_salt=128)
        verifier = ctx.get_common_password_verifier(ctx.get_common_password_hash(int.from_bytes(salt, "big")))
        server_ctx = SRPContext("Pair-Setup", prime=prime, generator=gen, hash_func=hashlib.sha512, bits_salt=128)
        server = SRPServerSession(server_ctx, format(verifier, "x"), b_private.hex())
        big_b = int(server.public, 16)
        big_a = pow(int(gen, 16) if isinstance(gen, str) else gen, a, int(prime, 16))
        if top_byte_set(big_b) and top_byte_set(big_a):
            chosen = (b_private, salt, server, big_b)
            break
    assert chosen, "no server private value fits"
    b_private, salt, server, big_b = chosen
    b_bytes = big_b.to_bytes(384, "big")

    client = SRPAuthHandler()
    client.pairing_id = CLIENT_ID
    with fixed_urandom(CLIENT_SEED, CLIENT_EPH):
        client.initialize()

    m1 = {"_pd": write_tlv({TlvValue.Method: b"\x00", TlvValue.SeqNo: b"\x01"}), "_pwTy": 1, "_x": XID0}
    m2 = {
        "_pd": write_tlv({TlvValue.SeqNo: b"\x02", TlvValue.Salt: salt, TlvValue.PublicKey: b_bytes, 27: b"\x01"}),
        "_pwTy": 1,
    }

    client.step1(PIN)
    big_a_bytes, proof = client.step2(b_bytes, salt)
    session_key = bytes.fromhex(client._session.key)  # K = H(S); pylint: disable=protected-access
    srp_session = client._session  # pylint: disable=protected-access
    premaster = srp_session._context.get_client_premaster_secret(  # S; pylint: disable=protected-access
        srp_session._password_hash, srp_session._server_public, srp_session._this_private, srp_session._common_secret
    )
    assert len(big_a_bytes) == 384 and top_byte_set(premaster), "leading-zero rule"
    m3 = {
        "_pd": write_tlv({TlvValue.SeqNo: b"\x03", TlvValue.PublicKey: big_a_bytes, TlvValue.Proof: proof}),
        "_pwTy": 1,
        "_x": XID0 + 1,
    }

    server.process(big_a_bytes.hex(), salt.hex())
    assert server.verify_proof(proof.hex().encode()), (
        "the server refuses pyatv's proof (hex as bytes, as server_auth passes it)"
    )
    m2_proof = bytes.fromhex(server.key_proof_hash)
    assert m2_proof == hashlib.sha512(big_a_bytes + proof + session_key).digest()
    m4 = {"_pd": write_tlv({TlvValue.Proof: m2_proof, TlvValue.SeqNo: b"\x04"})}

    m5_sealed = client.step3(name=NAME)
    m5 = {"_pd": write_tlv({TlvValue.SeqNo: b"\x05", TlvValue.EncryptedData: m5_sealed}), "_pwTy": 1, "_x": XID0 + 2}

    enc_key = hkdf_expand("Pair-Setup-Encrypt-Salt", "Pair-Setup-Encrypt-Info", session_key)
    controller_x = hkdf_expand("Pair-Setup-Controller-Sign-Salt", "Pair-Setup-Controller-Sign-Info", session_key)
    accessory_x = hkdf_expand("Pair-Setup-Accessory-Sign-Salt", "Pair-Setup-Accessory-Sign-Info", session_key)
    m5_inner = chacha20.Chacha20Cipher8byteNonce(enc_key, enc_key).decrypt(m5_sealed, nonce=b"PS-Msg05")

    box_sign = Ed25519PrivateKey.from_private_bytes(BOX_SEED)
    box_ltpk = raw_public(box_sign)
    device_info = checked_pack({"name": "Fake ATV", "model": "AppleTV14,1"})
    m6_inner = write_tlv(
        {
            TlvValue.Identifier: ATV_ID,
            TlvValue.PublicKey: box_ltpk,
            TlvValue.Signature: box_sign.sign(accessory_x + ATV_ID + box_ltpk),
            17: device_info,
        }
    )
    m6_sealed = chacha20.Chacha20Cipher8byteNonce(enc_key, enc_key).encrypt(m6_inner, nonce=b"PS-Msg06")
    m6 = {"_pd": write_tlv({TlvValue.SeqNo: b"\x06", TlvValue.EncryptedData: m6_sealed})}
    creds = client.step4(m6_sealed)
    assert (creds.ltpk, creds.ltsk, creds.atv_id, creds.client_id) == (box_ltpk, CLIENT_SEED, ATV_ID, CLIENT_ID)

    # A box that signs M6 with a key other than the one it sends (the signature check must refuse it).
    m6_bad_inner = write_tlv(
        {
            TlvValue.Identifier: ATV_ID,
            TlvValue.PublicKey: box_ltpk,
            TlvValue.Signature: Ed25519PrivateKey.from_private_bytes(OTHER_SEED).sign(accessory_x + ATV_ID + box_ltpk),
        }
    )
    m6_bad_sealed = chacha20.Chacha20Cipher8byteNonce(enc_key, enc_key).encrypt(m6_bad_inner, nonce=b"PS-Msg06")

    v["pin"] = PIN
    v["name"] = NAME
    v["xid"] = XID0
    v["srp_a"] = CLIENT_SEED.hex()
    v["srp_b"] = b_private.hex()
    v["salt"] = salt.hex()
    v["server_pub"] = b_bytes.hex()
    v["client_pub"] = big_a_bytes.hex()
    v["proof_m1"] = proof.hex()
    v["proof_m2"] = m2_proof.hex()
    v["srp_k"] = session_key.hex()
    v["setup_derived"] = enc_key.hex()
    v["controller_x"] = controller_x.hex()
    v["accessory_x"] = accessory_x.hex()
    v["client_sign"] = CLIENT_SEED.hex()
    v["client_public"] = raw_public(Ed25519PrivateKey.from_private_bytes(CLIENT_SEED)).hex()
    v["box_public"] = box_ltpk.hex()
    v["atv_identity"] = ATV_ID.decode()
    v["client_identity"] = CLIENT_ID.decode()
    v["m1_opack"] = checked_pack(m1).hex()
    v["m1_frame"] = frame(PS_START, checked_pack(m1)).hex()
    v["m2_opack"] = checked_pack(m2).hex()
    v["m3_opack"] = checked_pack(m3).hex()
    v["m3_frame"] = frame(PS_NEXT, checked_pack(m3)).hex()
    v["m4_opack"] = checked_pack(m4).hex()
    v["m5_inner"] = m5_inner.hex()
    v["m5_sealed"] = m5_sealed.hex()
    v["m5_opack"] = checked_pack(m5).hex()
    v["m6_inner"] = m6_inner.hex()
    v["m6_opack"] = checked_pack(m6).hex()
    v["m6_bad_signature_opack"] = checked_pack(
        {"_pd": write_tlv({TlvValue.SeqNo: b"\x06", TlvValue.EncryptedData: m6_bad_sealed})}
    ).hex()
    v["m4_wrong_pin_opack"] = checked_pack(
        {"_pd": write_tlv({TlvValue.Error: bytes([ErrorCode.Authentication]), TlvValue.SeqNo: b"\x04"})}
    ).hex()
    v["m2_backoff_opack"] = checked_pack(
        {
            "_pd": write_tlv(
                {TlvValue.SeqNo: b"\x02", TlvValue.Error: bytes([ErrorCode.BackOff]), TlvValue.BackOff: b"\x1e\x00"}
            )
        }
    ).hex()
    return v


def session_vectors(client_encrypt, server_encrypt):
    """The connect sequence after pair-verify, both directions, in pyatv's order (research 7.3).

    The client's xids continue from pair-verify (M1 took XID0, M3 XID0 + 1). The box's answers are those
    of pyatv's fake device (send_response: _i, _x, _t, _c), plus the push the house's box sent unasked
    after connecting (docs/research/hardware-2026-12-04.md, T4: TVSystemStatus state 3), placed here
    right after the _systemInfo answer, which is where tests/helpers/fake_atv.lua puts it.
    """
    out = Session(client_encrypt)
    inb = Session(server_encrypt)
    xid = XID0 + 2
    steps = []

    def request(name, content, answer, kind=2):
        nonlocal xid
        message = {"_i": name, "_t": kind, "_c": content, "_x": xid}
        payload = checked_pack(message)
        step = {"name": name, "send_opack": payload.hex(), "send_frame": out.seal(payload).hex()}
        if answer is not None:
            reply = {"_i": name, "_x": xid, "_t": 3, "_c": answer}
            reply_payload = checked_pack(reply)
            step["answer_opack"] = reply_payload.hex()
            step["answer_frame"] = inb.seal(reply_payload).hex()
        xid += 1
        steps.append(step)
        return step

    def push(name, content, event_xid=1234):
        payload = checked_pack({"_i": name, "_x": event_xid, "_t": 1, "_c": content})
        steps.append({"name": name, "push_opack": payload.hex(), "push_frame": inb.seal(payload).hex()})

    system_info = {
        "_bf": 0,
        "_cf": 512,
        "_clFl": 128,
        "_i": RP_ID,
        "_idsID": CLIENT_ID,
        "_pubID": PUB_ID,
        "_sf": 256,
        "_sv": "170.18",
        "model": "iPhone10,6",
        "name": NAME,
    }
    request("_systemInfo", system_info, {})
    push("TVSystemStatus", {"state": 3})
    request("_touchStart", {"_height": 1000.0, "_tFl": 0, "_width": 1000.0}, {})
    request("_sessionStart", {"_srvT": "com.apple.tvremoteservices", "_sid": LOCAL_SID}, {"_sid": REMOTE_SID})
    request("TVRCSessionStart", {"ProtocolVersionKey": "1.2"}, {"ProtocolVersionKey": "1.2"})
    request("_tiStart", {}, {})
    request("_interest", {"_regEvents": ["_iMC"]}, None, kind=1)
    request("FetchAttentionState", {}, {"state": 3})
    request("_interest", {"_regEvents": ["SystemStatus"]}, None, kind=1)
    request("_interest", {"_regEvents": ["TVSystemStatus"]}, None, kind=1)
    # After connecting: a sleep push, a release-only Wake (research 7.9) and its answer, the error answer
    # of a box with no handler (research 8.3), and the clean disconnect of research 7.11.
    push("TVSystemStatus", {"state": 1})
    request("_hidC", {"_hBtS": 2, "_hidC": 13}, {})
    push("TVSystemStatus", {"state": 3})
    step = request("FetchAttentionState", {}, None)
    error = {
        "_i": "FetchAttentionState",
        "_x": xid - 1,
        "_t": 3,
        "_ec": 58822,
        "_ed": "RPErrorDomain",
        "_em": "No request handler",
    }
    error_payload = checked_pack(error)
    step["answer_opack"] = error_payload.hex()
    step["answer_frame"] = inb.seal(error_payload).hex()
    request("_interest", {"_deregEvents": ["_iMC"]}, None, kind=1)
    request("_interest", {"_deregEvents": ["SystemStatus"]}, None, kind=1)
    request("_interest", {"_deregEvents": ["TVSystemStatus"]}, None, kind=1)
    request("_sessionStop", {"_srvT": "com.apple.tvremoteservices", "_sid": REMOTE_SID << 32 | LOCAL_SID}, {})
    request("_touchStop", {"_i": 1}, {})
    request("_tiStop", {}, {})
    return {
        "xid": XID0 + 2,
        "local_sid": LOCAL_SID,
        "remote_sid": REMOTE_SID,
        "rp_id": RP_ID,
        "pub_id": PUB_ID,
        "name": NAME,
        "float_1000": struct.pack("<d", 1000.0).hex(),
        "steps": steps,
    }


HEADER = """-- Generated by tools/proto/vectors_protocol.py (VM only) with pyatv 0.18.0; do not edit by hand.
-- Regenerate: .venv/bin/python -I tools/proto/vectors_protocol.py
-- Every key is invented (seeds of one repeated byte, docs/research/companion-protocol.md 6.4) and
-- every identifier is a placeholder (docs/scaffold-design.md 2). Byte strings are lower-case hex.
"""


def lua_value(value, indent):
    pad = "\t" * indent
    if isinstance(value, dict):
        lines = ["{"]
        for key in value:
            lines.append(f"{pad}\t{key} = {lua_value(value[key], indent + 1)},")
        lines.append(pad + "}")
        return "\n".join(lines)
    if isinstance(value, list):
        lines = ["{"]
        for item in value:
            lines.append(f"{pad}\t{lua_value(item, indent + 1)},")
        lines.append(pad + "}")
        return "\n".join(lines)
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    text = value.replace("\\", "\\\\").replace('"', '\\"')
    if len(text) <= HEX_CHUNK:
        return '"' + text + '"'
    # Long hex strings are cut into pieces joined with .., so every line keeps to .luacheckrc's 120 columns.
    pieces = [text[i : i + HEX_CHUNK] for i in range(0, len(text), HEX_CHUNK)]
    return ("\n" + pad + "\t.. ").join('"' + piece + '"' for piece in pieces)


HEX_CHUNK = 80


def write_lua(path, description, table):
    text = HEADER + description + "\nreturn " + lua_value(table, 0) + "\n"
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)
    print(f"wrote {path}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out-dir", default=os.path.join("tests", "fixtures"))
    args = parser.parse_args()
    os.makedirs(args.out_dir, exist_ok=True)
    verify = verify_vectors()
    setup = setup_vectors()
    write_lua(
        os.path.join(args.out_dir, "pairing_vectors.lua"),
        "-- Pair-setup (M1-M6) and pair-verify (M1-M4) for tests/spec/pairing_spec.lua.",
        {"verify": verify, "setup": setup},
    )
    session = session_vectors(bytes.fromhex(verify["client_encrypt"]), bytes.fromhex(verify["server_encrypt"]))
    write_lua(
        os.path.join(args.out_dir, "companion_vectors.lua"),
        "-- The encrypted session after pair-verify, for tests/spec/companion_spec.lua and\n"
        "-- tests/helpers/fake_atv.lua; the keys are pairing_vectors.lua's verify.client_encrypt and\n"
        "-- verify.server_encrypt.",
        session,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
