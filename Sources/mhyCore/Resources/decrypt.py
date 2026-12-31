#!/usr/bin/env python3
import ctypes
import hashlib
import hmac
import json
import os
import plistlib
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time
import zipfile
from dataclasses import dataclass, field
from typing import Any, Optional


M32 = 0xFFFFFFFF
M64 = 0xFFFFFFFFFFFFFFFF
BLOCK = 16
PAGE_BYTES = 4096


def be32(b: bytes) -> int:
    return struct.unpack(">I", b)[0]


def le32(b: bytes) -> int:
    return struct.unpack("<I", b)[0]


def le64(b: bytes) -> int:
    return struct.unpack("<Q", b)[0]


def u32(x: int) -> int:
    return x & M32


def u64(x: int) -> int:
    return x & M64


def u8(x: int) -> int:
    return x & 0xFF


def rotr32(x: int, n: int) -> int:
    x &= M32
    n &= 31
    return ((x >> n) | (x << (32 - n))) & M32 if n else x


def rotl32(x: int, n: int) -> int:
    x &= M32
    n &= 31
    return ((x << n) | (x >> (32 - n))) & M32 if n else x


def rotl8(x: int, n: int) -> int:
    x &= 0xFF
    n &= 7
    return ((x << n) | (x >> (8 - n))) & 0xFF if n else x


def go_int32(x: int) -> int:
    x &= M32
    return x - 0x100000000 if x & 0x80000000 else x


def go_mod_int32(a: int, b: int) -> int:
    a = go_int32(a)
    q = abs(a) // abs(b)
    r = abs(a) - q * abs(b)
    return -r if a < 0 else r


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def xor_bytes(a: bytes, b: bytes) -> bytes:
    return bytes(x ^ y for x, y in zip(a, b))


_AES_SBOX = (
    0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
    0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
    0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
    0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
    0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
    0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
    0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
    0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
    0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
    0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
    0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
    0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
    0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
    0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
    0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
    0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16,
)
_AES_INV_SBOX = [0] * 256
for _i, _v in enumerate(_AES_SBOX):
    _AES_INV_SBOX[_v] = _i
_AES_RCON = (0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1B, 0x36)


def _aes_expand_key(key: bytes) -> list[bytes]:
    if len(key) != 16:
        raise ValueError("AES-128 key must be 16 bytes")
    words = [list(key[i:i + 4]) for i in range(0, 16, 4)]
    for i in range(4, 44):
        temp = words[i - 1][:]
        if i % 4 == 0:
            temp = temp[1:] + temp[:1]
            temp = [_AES_SBOX[b] for b in temp]
            temp[0] ^= _AES_RCON[i // 4 - 1]
        words.append([words[i - 4][j] ^ temp[j] for j in range(4)])
    return [bytes(b for word in words[r * 4:(r + 1) * 4] for b in word) for r in range(11)]


def _aes_mul(a: int, b: int) -> int:
    result = 0
    for _ in range(8):
        if b & 1:
            result ^= a
        high = a & 0x80
        a = (a << 1) & 0xFF
        if high:
            a ^= 0x1B
        b >>= 1
    return result


def _aes_shift_rows(s: list[int], inverse: bool = False) -> list[int]:
    if inverse:
        idx = [0, 13, 10, 7, 4, 1, 14, 11, 8, 5, 2, 15, 12, 9, 6, 3]
    else:
        idx = [0, 5, 10, 15, 4, 9, 14, 3, 8, 13, 2, 7, 12, 1, 6, 11]
    return [s[i] for i in idx]


def _aes_mix_columns(s: list[int], inverse: bool = False) -> list[int]:
    out = [0] * 16
    for c in range(4):
        a0, a1, a2, a3 = s[c * 4:c * 4 + 4]
        if inverse:
            out[c * 4 + 0] = _aes_mul(a0, 14) ^ _aes_mul(a1, 11) ^ _aes_mul(a2, 13) ^ _aes_mul(a3, 9)
            out[c * 4 + 1] = _aes_mul(a0, 9) ^ _aes_mul(a1, 14) ^ _aes_mul(a2, 11) ^ _aes_mul(a3, 13)
            out[c * 4 + 2] = _aes_mul(a0, 13) ^ _aes_mul(a1, 9) ^ _aes_mul(a2, 14) ^ _aes_mul(a3, 11)
            out[c * 4 + 3] = _aes_mul(a0, 11) ^ _aes_mul(a1, 13) ^ _aes_mul(a2, 9) ^ _aes_mul(a3, 14)
        else:
            out[c * 4 + 0] = _aes_mul(a0, 2) ^ _aes_mul(a1, 3) ^ a2 ^ a3
            out[c * 4 + 1] = a0 ^ _aes_mul(a1, 2) ^ _aes_mul(a2, 3) ^ a3
            out[c * 4 + 2] = a0 ^ a1 ^ _aes_mul(a2, 2) ^ _aes_mul(a3, 3)
            out[c * 4 + 3] = _aes_mul(a0, 3) ^ a1 ^ a2 ^ _aes_mul(a3, 2)
    return out


def _aes_encrypt_block_pure(block: bytes, round_keys: list[bytes]) -> bytes:
    s = [block[i] ^ round_keys[0][i] for i in range(16)]
    for rnd in range(1, 10):
        s = [_AES_SBOX[b] for b in s]
        s = _aes_shift_rows(s)
        s = _aes_mix_columns(s)
        s = [s[i] ^ round_keys[rnd][i] for i in range(16)]
    s = [_AES_SBOX[b] for b in s]
    s = _aes_shift_rows(s)
    s = [s[i] ^ round_keys[10][i] for i in range(16)]
    return bytes(s)


def _aes_decrypt_block_pure(block: bytes, round_keys: list[bytes]) -> bytes:
    s = [block[i] ^ round_keys[10][i] for i in range(16)]
    for rnd in range(9, 0, -1):
        s = _aes_shift_rows(s, True)
        s = [_AES_INV_SBOX[b] for b in s]
        s = [s[i] ^ round_keys[rnd][i] for i in range(16)]
        s = _aes_mix_columns(s, True)
    s = _aes_shift_rows(s, True)
    s = [_AES_INV_SBOX[b] for b in s]
    s = [s[i] ^ round_keys[0][i] for i in range(16)]
    return bytes(s)


class _CommonCryptoAES:
    _lib = None
    _loaded = False

    @classmethod
    def available(cls) -> bool:
        if cls._loaded:
            return cls._lib is not None
        cls._loaded = True
        if sys.platform != "darwin" or os.environ.get("UNFAIRPLAY_PURE_AES"):
            return False
        try:
            lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
            lib.CCCrypt.argtypes = [
                ctypes.c_uint32, ctypes.c_uint32, ctypes.c_uint32,
                ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p,
                ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p,
                ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t),
            ]
            lib.CCCrypt.restype = ctypes.c_int32
            cls._lib = lib
            return True
        except Exception:
            cls._lib = None
            return False

    @classmethod
    def cbc(cls, data: bytes, key: bytes, iv: bytes, encrypt: bool) -> bytes:
        if len(data) == 0:
            return b""
        if len(data) % 16 or len(key) != 16 or len(iv) != 16:
            raise ValueError("invalid AES-CBC geometry")
        out = ctypes.create_string_buffer(len(data))
        moved = ctypes.c_size_t(0)
        status = cls._lib.CCCrypt(
            0 if encrypt else 1, 0, 0, bytes(key), 16, bytes(iv),
            bytes(data), len(data), out, len(data), ctypes.byref(moved),
        )
        if status != 0 or moved.value != len(data):
            raise RuntimeError(f"CommonCrypto CCCrypt failed: {status}")
        return out.raw[:len(data)]


def aes_cbc_encrypt(data: bytes, key: bytes, iv: bytes) -> bytes:
    if len(data) % 16 or len(key) != 16 or len(iv) != 16:
        raise ValueError("invalid AES-CBC geometry")
    if _CommonCryptoAES.available():
        return _CommonCryptoAES.cbc(data, key, iv, True)
    rk = _aes_expand_key(key)
    out = bytearray()
    prev = bytes(iv)
    for off in range(0, len(data), 16):
        block = xor_bytes(data[off:off + 16], prev)
        enc = _aes_encrypt_block_pure(block, rk)
        out.extend(enc)
        prev = enc
    return bytes(out)


def aes_cbc_decrypt(data: bytes, key: bytes, iv: bytes) -> bytes:
    if len(data) % 16 or len(key) != 16 or len(iv) != 16:
        raise ValueError("invalid AES-CBC geometry")
    if _CommonCryptoAES.available():
        return _CommonCryptoAES.cbc(data, key, iv, False)
    rk = _aes_expand_key(key)
    out = bytearray()
    prev = bytes(iv)
    for off in range(0, len(data), 16):
        block = data[off:off + 16]
        dec = _aes_decrypt_block_pure(block, rk)
        out.extend(xor_bytes(dec, prev))
        prev = block
    return bytes(out)


def aes_block_encrypt(block: bytes, key: bytes) -> bytes:
    if len(block) != 16 or len(key) != 16:
        raise ValueError("AES block geometry")
    return aes_cbc_encrypt(block, key, bytes(16))


def aes_block_decrypt(block: bytes, key: bytes) -> bytes:
    if len(block) != 16 or len(key) != 16:
        raise ValueError("AES block geometry")
    return aes_cbc_decrypt(block, key, bytes(16))


CURRENT_SINF_REQUIRED_RIGHTS = (
    "veID", "plat", "aver", "tran", "sing", "song", "tool", "medi", "mode",
)
MAXIMUM_CURRENT_SINF_RIGHTS_BYTES = 256


class SINFError(Exception):
    pass


class CurrentSINFProfileMismatch(Exception):
    pass


class AccountMismatchError(Exception):
    pass


@dataclass(frozen=True)
class SINFSelector:
    user: int
    key: int

    def identifier(self) -> str:
        return f"{self.user:08x}:{self.key:08x}"


@dataclass
class SINFAtom:
    typ: str
    start: int
    end: int


def parse_clear_atom(blob: bytes, offset: int, limit: int) -> SINFAtom:
    if offset < 0 or limit > len(blob) or limit - offset < 8:
        raise SINFError("atom is truncated")
    size = be32(blob[offset:offset + 4])
    if size < 8 or size > limit - offset:
        raise SINFError("atom has invalid bounds")
    return SINFAtom(blob[offset + 4:offset + 8].decode("latin1"), offset, offset + size)


def sinf_atoms(blob: bytes, start: int, end: int) -> list[SINFAtom]:
    result: list[SINFAtom] = []
    cursor = start
    while cursor < end:
        if end - cursor < 8:
            raise SINFError("SINF atom list has a truncated header")
        size = be32(blob[cursor:cursor + 4])
        if size < 8 or size > end - cursor:
            raise SINFError("SINF atom has invalid bounds")
        result.append(SINFAtom(blob[cursor + 4:cursor + 8].decode("latin1"), cursor + 8, cursor + size))
        cursor += size
    return result


def unique_atom(atoms: list[SINFAtom], typ: str) -> SINFAtom:
    found = None
    count = 0
    for atom in atoms:
        if atom.typ == typ:
            found = atom
            count += 1
    if count != 1 or found is None:
        raise SINFError(f'SINF requires one "{typ}" atom, found {count}')
    return found


def parse_sinf_fields(blob: bytes) -> list[SINFAtom]:
    roots = sinf_atoms(blob, 0, len(blob))
    if len(roots) != 1 or roots[0].typ != "sinf" or roots[0].start != 8 or roots[0].end != len(blob):
        raise SINFError("SINF must contain one complete root atom")
    children = sinf_atoms(blob, roots[0].start, roots[0].end)
    schi = unique_atom(children, "schi")
    return sinf_atoms(blob, schi.start, schi.end)


def sinf_selector(blob: bytes, fields: list[SINFAtom]) -> SINFSelector:
    user = unique_atom(fields, "user")
    key = unique_atom(fields, "key ")
    if user.end - user.start != 4 or key.end - key.start != 4:
        raise SINFError("SINF user/key atom has invalid geometry")
    return SINFSelector(be32(blob[user.start:user.end]), be32(blob[key.start:key.end]))


def parse_sinf_selector(blob: bytes) -> SINFSelector:
    return sinf_selector(blob, parse_sinf_fields(blob))


def sinf_private_payload(blob: bytes, fields: list[SINFAtom]) -> bytes:
    priv = unique_atom(fields, "priv")
    if priv.start < 0 or priv.end < priv.start or priv.end > len(blob):
        raise SINFError("SINF priv atom has invalid bounds")
    return blob[priv.start:priv.end]


def current_sinf_rights_payload_geometry(rights: bytes) -> None:
    if len(rights) < 80 or len(rights) > MAXIMUM_CURRENT_SINF_RIGHTS_BYTES or len(rights) % 8 != 0:
        raise SINFError(f"current SINF rights have invalid geometry: {len(rights)} bytes")


def current_sinf_rights_geometry(rights: bytes) -> int:
    current_sinf_rights_payload_geometry(rights)
    named_bytes = len(rights) - 8
    seen: set[str] = set()
    for index in range(named_bytes // 8):
        name_bytes = rights[index * 8:index * 8 + 4]
        if any(value < 0x20 or value > 0x7E for value in name_bytes):
            raise SINFError(f"current SINF right {index} has an invalid name")
        name = name_bytes.decode("latin1")
        if name in seen:
            raise SINFError(f'current SINF rights contain duplicate "{name}"')
        seen.add(name)
        if index < len(CURRENT_SINF_REQUIRED_RIGHTS) and name != CURRENT_SINF_REQUIRED_RIGHTS[index]:
            raise SINFError(
                f"current SINF right {index} is {name!r}, want {CURRENT_SINF_REQUIRED_RIGHTS[index]!r}"
            )
        if index == len(CURRENT_SINF_REQUIRED_RIGHTS) and name != "hi32":
            raise SINFError(f'current SINF right {index} is "{name}", want "hi32"')
    return named_bytes


@dataclass
class SINFDiagnostic:
    path: str = ""
    sha256: str = ""
    bytes: int = 0
    selector: Optional[SINFSelector] = None
    private_bytes: int = 0
    rights_bytes: int = 0
    atoms: list[str] = field(default_factory=list)
    current_layout: bool = False
    legacy_markers: bool = False


def inspect_sinf(data: bytes) -> SINFDiagnostic:
    result = SINFDiagnostic(sha256=sha256_hex(data), bytes=len(data))
    try:
        fields = parse_sinf_fields(data)
        selector = sinf_selector(data, fields)
    except Exception as exc:
        raise SINFError(str(exc)) from exc
    result.selector = selector
    rights = b""
    private = b""
    for atom in fields:
        result.atoms.append(atom.typ)
        if atom.typ == "priv":
            result.private_bytes = atom.end - atom.start
            private = data[atom.start:atom.end]
        if atom.typ == "righ":
            rights = data[atom.start:atom.end]
            result.rights_bytes = len(rights)
        if atom.typ in ("crdt", "asdt"):
            result.legacy_markers = True
    try:
        current_sinf_rights_payload_geometry(rights)
        if len(private) == 360 + len(rights):
            trailer_bytes = len(private) % 16
            current = trailer_bytes in (0, 8) and all(v == 0 for v in private[len(private) - trailer_bytes:])
            result.current_layout = current
    except SINFError:
        pass
    return result


CURRENT_SINF_MODEL_V1_BYTES = 8 + 4 + 4 + 32 + 16 + 16 + 16 * 256
CURRENT_SINF_MODEL_V2_BYTES = 8 + 4 + 4 + 32 + 4 + 4 + 16 + 16 + 16 * 256
CURRENT_SINF_V3_SOURCE_BYTES = 27 * BLOCK
CURRENT_SINF_MODEL_V3_BYTES = (
    8 + 4 + 4 + 32 + 4 + 4 + 4 + 4 + 4 + 16 + 16 * 256
    + CURRENT_SINF_V3_SOURCE_BYTES + 16 * 256
)
LEGACY_SINF_MODEL_MAGIC = b"FPS26A4\x00"
ENROLLMENT_MODEL_V1_MAGIC = b"FPSENR1\x00"
ENROLLMENT_MODEL_V2_MAGIC = b"FPSENR2\x00"
ENROLLMENT_MODEL_V3_MAGIC = b"FPSENR3\x00"
MAXIMUM_ENROLLMENT_MODELS = 256
MAXIMUM_CURRENT_SINF_RIGHTS_BYTES = 256


@dataclass
class CurrentSINFModel:
    version: int
    model_identity: bytes
    selector: Optional[SINFSelector]
    key: bytes
    whitening: bytes = b""
    input_decode: bytes = b""
    source_offset: int = 0
    source_bytes: int = 0
    final_xor: int = 0
    output_encode: bytes = b""
    output_mask: bytes = b""
    post_decode: bytes = b""


def validate_byte_permutations(kind: str, tables: bytes) -> None:
    if len(tables) == 0 or len(tables) % 256 != 0:
        raise SINFError(f"current SINF {kind} tables have invalid size")
    for position in range(len(tables) // 256):
        seen = [False] * 256
        for value in tables[position * 256:(position + 1) * 256]:
            if seen[value]:
                raise SINFError(f"current SINF {kind} table {position} is not a permutation")
            seen[value] = True


def parse_current_sinf_model(pack: bytes) -> CurrentSINFModel:
    if len(pack) < 16 or le32(pack[12:16]) != len(pack):
        raise SINFError("invalid current SINF model envelope")
    if (
        len(pack) == CURRENT_SINF_MODEL_V1_BYTES
        and pack[:8] in (LEGACY_SINF_MODEL_MAGIC, ENROLLMENT_MODEL_V1_MAGIC)
        and le32(pack[8:12]) == 1
    ):
        version = 1
        model_identity = pack[16:48]
        selector = None
        payload_offset = 48
    elif (
        len(pack) == CURRENT_SINF_MODEL_V2_BYTES
        and pack[:8] == ENROLLMENT_MODEL_V2_MAGIC
        and le32(pack[8:12]) == 2
    ):
        version = 2
        model_identity = pack[16:48]
        selector = SINFSelector(le32(pack[48:52]), le32(pack[52:56]))
        payload_offset = 56
    elif (
        len(pack) == CURRENT_SINF_MODEL_V3_BYTES
        and pack[:8] == ENROLLMENT_MODEL_V3_MAGIC
        and le32(pack[8:12]) == 3
    ):
        version = 3
        model_identity = pack[16:48]
        selector = SINFSelector(le32(pack[48:52]), le32(pack[52:56]))
        source_offset = go_int32(le32(pack[56:60]))
        source_bytes = le32(pack[60:64])
        final_xor = pack[64]
        if (
            pack[65] != 0 or pack[66] != 0 or pack[67] != 0
            or source_offset < 0 or source_bytes != CURRENT_SINF_V3_SOURCE_BYTES
        ):
            raise SINFError("invalid current SINF version 3 geometry")
        payload_offset = 68
    else:
        raise SINFError("invalid current SINF model envelope")

    if version < 3:
        key = pack[payload_offset:payload_offset + 16]
        whitening = pack[payload_offset + 16:payload_offset + 32]
        input_decode = pack[payload_offset + 32:]
        model = CurrentSINFModel(
            version=version, model_identity=model_identity, selector=selector,
            key=key, whitening=whitening, input_decode=input_decode,
        )
        validate_byte_permutations("input", model.input_decode)
        return model

    key = pack[payload_offset:payload_offset + 16]
    cursor = payload_offset + 16
    output_encode = pack[cursor:cursor + 16 * 256]
    cursor += 16 * 256
    output_mask = pack[cursor:cursor + CURRENT_SINF_V3_SOURCE_BYTES]
    cursor += CURRENT_SINF_V3_SOURCE_BYTES
    post_decode = pack[cursor:cursor + 16 * 256]
    model = CurrentSINFModel(
        version=version, model_identity=model_identity, selector=selector, key=key,
        source_offset=source_offset, source_bytes=source_bytes, final_xor=final_xor,
        output_encode=output_encode, output_mask=output_mask, post_decode=post_decode,
    )
    validate_byte_permutations("output", model.output_encode)
    validate_byte_permutations("post-codec", model.post_decode)
    return model


def private_model_permissions(mode: int, kind: str) -> None:
    if mode & 0o077:
        raise PermissionError(
            f"FairPlay enrollment model {kind} must not be accessible by group or other users"
        )


def read_enrollment_model(path: str) -> bytes:
    try:
        info = os.stat(path)
    except OSError as exc:
        raise IOError(f"inspect FairPlay enrollment model: {exc}") from exc
    if not stat.S_ISREG(info.st_mode):
        raise IOError("FairPlay enrollment model is not a regular file")
    private_model_permissions(info.st_mode, "file")
    try:
        with open(path, "rb") as handle:
            return handle.read()
    except OSError as exc:
        raise IOError(f"read FairPlay enrollment model: {exc}") from exc


def read_enrollment_model_registry(path: str) -> list[bytes]:
    try:
        info = os.stat(path)
    except OSError as exc:
        raise IOError(f"inspect FairPlay enrollment model registry: {exc}") from exc
    if not stat.S_ISDIR(info.st_mode):
        raise IOError("FairPlay enrollment model registry is not a directory")
    private_model_permissions(info.st_mode, "directory")
    packs: list[bytes] = []
    for name in sorted(os.listdir(path)):
        if not name.lower().endswith(".bin"):
            continue
        if len(packs) == MAXIMUM_ENROLLMENT_MODELS:
            raise IOError(
                f"FairPlay enrollment model registry contains more than {MAXIMUM_ENROLLMENT_MODELS} models"
            )
        full = os.path.join(path, name)
        if os.path.islink(full):
            raise IOError(f"FairPlay enrollment model registry contains a symlink: {name}")
        packs.append(read_enrollment_model(full))
    if not packs:
        raise IOError("FairPlay enrollment model registry contains no .bin models")
    return packs


def read_enrollment_model_selector(path: str) -> SINFSelector:
    model = parse_current_sinf_model(read_enrollment_model(path))
    if model.selector is None:
        raise SINFError("enrollment model has no bound SINF selector")
    return model.selector


def logical_from_inner_key(inner_key: bytes) -> bytes:
    out = bytearray(16)
    for word in range(4):
        decoded = be32(inner_key[word * 4:(word + 1) * 4])
        decoded = u32(decoded + u32(13 + word) * 0xA6B13D89)
        out[word * 4:(word + 1) * 4] = struct.pack("<I", decoded)
    return bytes(out)


def validate_current_sinf_private_plaintext(plaintext: bytes) -> None:
    expected = (("key ", 24), ("iviv", 24), ("tmpr", 24), ("righ", 0), ("name", 264))
    cursor = 0
    for index, (typ, size) in enumerate(expected):
        try:
            atom = parse_clear_atom(plaintext, cursor, len(plaintext))
        except SINFError as exc:
            raise CurrentSINFProfileMismatch(f"plaintext atom {index}: {exc}") from exc
        if atom.typ != typ:
            raise CurrentSINFProfileMismatch(f"plaintext has invalid {typ} atom")
        if typ == "righ":
            try:
                current_sinf_rights_payload_geometry(plaintext[cursor + 8:atom.end])
            except SINFError as exc:
                raise CurrentSINFProfileMismatch(f"plaintext has invalid rights: {exc}") from exc
        elif atom.end - cursor != size:
            raise CurrentSINFProfileMismatch(f"plaintext has invalid {typ} atom")
        cursor = atom.end
    if cursor != len(plaintext):
        raise CurrentSINFProfileMismatch("plaintext has trailing data")


def current_sinf_private_plaintext_legacy(model: CurrentSINFModel, source: bytes) -> bytes:
    if len(source) < 48:
        raise CurrentSINFProfileMismatch("priv source is too short")
    body_bytes = len(source) - 16
    trailer_bytes = body_bytes % 16
    ciphertext_bytes = body_bytes - trailer_bytes
    if ciphertext_bytes < 32 or trailer_bytes not in (0, 8):
        raise CurrentSINFProfileMismatch("priv block geometry is invalid")
    encoded_bytes = 16 + ciphertext_bytes
    trailer = source[encoded_bytes:]
    if any(value != 0 for value in trailer):
        raise CurrentSINFProfileMismatch("priv trailer is not zero")
    logical = bytearray(encoded_bytes)
    for index, value in enumerate(source[:encoded_bytes]):
        position = index % 16
        external = value ^ model.whitening[position]
        logical[index] = model.input_decode[position * 256 + external]
    try:
        decrypted = aes_cbc_decrypt(bytes(logical[16:]), model.key, bytes(logical[:16]))
    except Exception as exc:
        raise SINFError(f"decode selected current SINF model: {exc}") from exc
    plaintext = decrypted + trailer
    validate_current_sinf_private_plaintext(plaintext)
    return plaintext


def validate_current_sinf_v3_plaintext(plaintext: bytes) -> None:
    if len(plaintext) != CURRENT_SINF_V3_SOURCE_BYTES:
        raise CurrentSINFProfileMismatch("version 3 plaintext has invalid size")
    if (
        plaintext[0:4] != b"itun" or be32(plaintext[4:8]) != 12
        or plaintext[8:12] != b"vers" or be32(plaintext[12:16]) != 1
    ):
        raise CurrentSINFProfileMismatch("version 3 plaintext has invalid header")
    expected = ((16, 24, "key "), (40, 24, "iviv"), (64, 24, "tmpr"), (88, 88, "righ"), (176, 264, "name"))
    for offset, size, typ in expected:
        if be32(plaintext[offset:offset + 4]) != size or plaintext[offset + 4:offset + 8] != typ.encode("latin1"):
            raise CurrentSINFProfileMismatch(f"version 3 plaintext has invalid {typ} field")
    if 176 + be32(plaintext[176:180]) != len(plaintext) + 8:
        raise CurrentSINFProfileMismatch("version 3 plaintext has invalid name geometry")


def current_sinf_private_key_v3(model: CurrentSINFModel, sinf: bytes, fields: list[SINFAtom]) -> bytes:
    private = unique_atom(fields, "priv")
    start = model.source_offset
    end = start + model.source_bytes
    if start < private.start or start > private.end or end < start or end > len(sinf):
        raise CurrentSINFProfileMismatch("version 3 source has invalid bounds")
    source = sinf[start:end]
    if len(source) != CURRENT_SINF_V3_SOURCE_BYTES:
        raise CurrentSINFProfileMismatch("version 3 source has invalid geometry")
    internal = bytearray(len(source))
    for offset in range(0, len(source), 16):
        internal[offset:offset + 16] = aes_block_decrypt(source[offset:offset + 16], model.key)
    plaintext = bytearray(len(source))
    for index, value in enumerate(internal):
        position = index % 16
        external = model.output_encode[position * 256 + value] ^ model.output_mask[index]
        plaintext[index] = model.post_decode[position * 256 + external] ^ model.final_xor
    validate_current_sinf_v3_plaintext(bytes(plaintext))
    return bytes(plaintext[24:40])


def current_sinf_private_key(model: CurrentSINFModel, sinf: bytes, fields: list[SINFAtom]) -> bytes:
    if model.version == 3:
        return current_sinf_private_key_v3(model, sinf, fields)
    source = sinf_private_payload(sinf, fields)
    plaintext = current_sinf_private_plaintext_legacy(model, source)
    return plaintext[8:24]


@dataclass
class KeyMaterial:
    logical_key: bytes
    evidence: dict[str, Any]


def resolve_logical_key_with_model(sinf: bytes, pack: bytes) -> KeyMaterial:
    model = parse_current_sinf_model(pack)
    model_sha = sha256_hex(pack)
    model_name = "external-current-sinf-" + model_sha[:16]
    supported = model.selector.identifier() if model.selector else ""
    return _resolve_logical_key(sinf, model, model_name, model_sha, "external-enrollment-model", supported)


def resolve_logical_key_with_models(sinf: bytes, packs: list[bytes]) -> KeyMaterial:
    selector = parse_sinf_selector(sinf)
    selected: Optional[KeyMaterial] = None
    selected_count = 0
    matched_selector = False
    for index, pack in enumerate(packs):
        try:
            model = parse_current_sinf_model(pack)
        except Exception as exc:
            raise SINFError(f"parse FairPlay model {index}: {exc}") from exc
        if model.selector is None:
            raise SINFError(f"FairPlay model {index} is version 1 and cannot be used in a registry")
        if model.selector != selector:
            continue
        matched_selector = True
        try:
            candidate = resolve_logical_key_with_model(sinf, pack)
        except (CurrentSINFProfileMismatch, AccountMismatchError):
            continue
        except Exception as exc:
            raise SINFError(f"FairPlay model {index}: {exc}") from exc
        selected_count += 1
        if selected_count > 1:
            raise SINFError(
                f"FairPlay model registry has multiple models that decode SINF for selector {selector.identifier()}"
            )
        selected = candidate
    if selected_count == 1 and selected is not None:
        return selected
    if matched_selector:
        raise SINFError(
            f"FairPlay model registry has no model that decodes SINF for selector {selector.identifier()}"
        )
    raise SINFError(f"FairPlay model registry has no model for selector {selector.identifier()}")


def _resolve_logical_key(
    sinf: bytes, model: CurrentSINFModel, model_name: str, model_sha: str,
    state_origin: str, supported_selector: str,
) -> KeyMaterial:
    fields = parse_sinf_fields(sinf)
    selector = sinf_selector(sinf, fields)
    private = sinf_private_payload(sinf, fields)
    profile = (
        f"{selector.identifier()} (sinf_sha256={sha256_hex(sinf)} "
        f"priv_bytes={len(private)} priv_sha256={sha256_hex(private)})"
    )
    if supported_selector and selector.identifier() != supported_selector:
        raise AccountMismatchError(
            f"enrollment model is bound to selector {supported_selector}, but IPA has {profile}"
        )
    try:
        inner_key = current_sinf_private_key(model, sinf, fields)
    except CurrentSINFProfileMismatch as exc:
        raise AccountMismatchError(
            f"enrollment model cannot decode SINF {profile}; recover a model from the account that acquired this IPA: {exc}"
        ) from exc
    except SINFError:
        raise
    except Exception as exc:
        raise SINFError(f"decode SINF {profile} with enrollment model: {exc}") from exc
    logical = logical_from_inner_key(inner_key)
    provider_kind = "current-sinf-whitebox-direct-v3" if model.version == 3 else "current-sinf-whitebox-direct-v1"
    evidence = {
        "provider_kind": provider_kind,
        "provider_status": 0,
        "selector_status": 0,
        "status_patched": False,
        "device_state_imported": False,
        "state_origin": state_origin,
        "hardware_backend": "none",
        "runtime_hardware_calls": 0,
        "request_selector": selector.identifier(),
        "model_name": model_name,
        "model_sha256": model_sha,
        "model_version": model.version,
        "model_identity_sha256": model.model_identity.hex(),
        "logical_key_sha256": sha256_hex(logical),
    }
    return KeyMaterial(logical_key=logical, evidence=evidence)


def resolve_logical_key(sinf: bytes) -> KeyMaterial:
    selector = parse_sinf_selector(sinf)
    fields = parse_sinf_fields(sinf)
    private = sinf_private_payload(sinf, fields)
    raise SINFError(
        f"FairPlay profile {selector.identifier()} (sinf_sha256={sha256_hex(sinf)} "
        f"priv_bytes={len(private)} priv_sha256={sha256_hex(private)}) requires a private "
        f"enrollment model; pass --model FILE or --model DIRECTORY"
    )


FIXED_PAGE_AES_KEY = bytes([
    0xF5, 0x88, 0xFF, 0xE1, 0x89, 0xF9, 0x89, 0xF8,
    0xE1, 0xF8, 0x89, 0xFE, 0x8A, 0xE1, 0xF4, 0xFE,
])
PAGE_FOLD_PERMUTATION = (
    (0, 1, 2, 3, 4, 5, 6, 7),
    (2, 1, 0, 3, 4, 7, 6, 5),
    (2, 0, 4, 1, 6, 3, 7, 5),
    (1, 2, 4, 0, 7, 3, 5, 6),
)
PAGE_FOLD_PAIR_XOR = (0x68547C2E, 0x7E05E1DE, 0xD495038B, 0x0AB24ADD)
PAGE_FOLD_OUTPUT_XOR = (0x5B7198C7, 0xEB5DE22C, 0x0F8AA8FA, 0xF6E1BB3F)


def app_mask_from_logical_key(logical: bytes) -> bytes:
    out = bytearray(16)
    for word in range(4):
        inner = u32(le32(logical[word * 4:(word + 1) * 4]) - u32(word + 13) * 0xA6B13D89)
        whitening = be32(FIXED_PAGE_AES_KEY[word * 4:(word + 1) * 4])
        out[word * 4:(word + 1) * 4] = struct.pack(">I", inner ^ whitening)
    return bytes(out)


def page_fold(data: bytes) -> bytes:
    initial = [struct.unpack(">H", data[i * 2:i * 2 + 2])[0] for i in range(8)]
    state = initial[:]
    for permutation in PAGE_FOLD_PERMUTATION:
        nxt = [0] * 8
        for pair in range(4):
            total = state[permutation[pair * 2]] + state[permutation[pair * 2 + 1]]
            square = u32(total * total ^ PAGE_FOLD_PAIR_XOR[pair] ^ (total >> 16))
            nxt[pair * 2] = square & 0xFFFF
            nxt[pair * 2 + 1] = (square >> 16) & 0xFFFF
        state = nxt

    def pack(high: int, low: int) -> int:
        return (state[high] << 16) | state[low]

    combined = (
        u32(pack(3, 2) + pack(1, 0)),
        u32(pack(6, 4) + pack(2, 0)),
        u32(pack(7, 5) + pack(3, 0)),
        u32(pack(7, 6) + pack(5, 4)),
    )
    output = bytearray(16)
    for pair, value in enumerate(combined):
        square = value * value
        folded = u32((square & M32) ^ ((square >> 32) & M32) ^ PAGE_FOLD_OUTPUT_XOR[pair])
        output[pair * 4:pair * 4 + 2] = struct.pack(">H", initial[pair * 2] ^ (folded & 0xFFFF))
        output[pair * 4 + 2:pair * 4 + 4] = struct.pack(">H", initial[pair * 2 + 1] ^ ((folded >> 16) & 0xFFFF))
    return bytes(output)


class PageKeyDeriver:
    def __init__(self, app_mask: bytes):
        effective = bytes(a ^ b for a, b in zip(FIXED_PAGE_AES_KEY, app_mask))
        self.key = effective

    def block_encrypt(self, block: bytes) -> bytes:
        return aes_block_encrypt(block, self.key)

    def page_key_with_padding(self, wrapped: bytes, padding: bytes) -> bytes:
        if len(wrapped) != 16 or len(padding) != 8:
            raise ValueError("invalid page key geometry")
        p0 = wrapped[8:] + padding
        p1 = wrapped
        p2 = padding + wrapped[:8]
        e0 = aes_block_encrypt(p0, self.key)
        e1 = aes_block_encrypt(p1, self.key)
        e2 = aes_block_encrypt(p2, self.key)
        state = page_fold(e0)
        state = bytes(a ^ b for a, b in zip(state, e1))
        state = page_fold(state)
        state = bytes(a ^ b for a, b in zip(state, e2))
        return page_fold(state)

    def page_key(self, wrapped: bytes, crypt_offset: int) -> bytes:
        padding = struct.pack(">Q", crypt_offset)
        return self.page_key_with_padding(wrapped, padding)


MH_MAGIC_32 = 0xFEEDFACE
MH_MAGIC_64 = 0xFEEDFACF
MH_CIGAM_32 = 0xCEFAEDFE
MH_CIGAM_64 = 0xCFFAEDFE
FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA
FAT_MAGIC_64 = 0xCAFEBABF
FAT_CIGAM_64 = 0xBFBAFECA
CPU_TYPE_ARM = 0x0000000C
CPU_TYPE_ARM64 = 0x0100000C
CPU_TYPE_ARM64_32 = 0x0200000C
LC_CODE_SIGNATURE = 0x1D
LC_SEGMENT = 0x01
LC_SEGMENT_64 = 0x19
LC_ENCRYPTION_INFO = 0x21
LC_ENCRYPTION_INFO_64 = 0x2C
SECTION_ATTR_PURE_INSTRUCTIONS = 0x80000000
SECTION_ATTR_SOME_INSTRUCTIONS = 0x00000400
CS_MAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CS_MAGIC_CODE_DIRECTORY = 0xFADE0C02


def macho_name(value: bytes) -> str:
    index = value.find(b"\x00")
    if index >= 0:
        value = value[:index]
    return value.decode("latin1")


@dataclass
class MachoLayout:
    cpu_type: int = 0
    cpu_subtype: int = 0
    crypt_offset: int = 0
    crypt_size: int = 0
    crypt_id: int = 0
    crypt_id_offset: int = 0
    signature_offset: int = 0
    signature_size: int = 0
    instruction_ranges: list[dict[str, Any]] = field(default_factory=list)


@dataclass
class MachoSlice:
    offset: int
    size: int
    layout: MachoLayout


def same_macho_layout(left: MachoLayout, right: MachoLayout) -> bool:
    return left == right


def macho_architecture(cpu_type: int, cpu_subtype: int) -> str:
    if cpu_type == CPU_TYPE_ARM:
        sub = cpu_subtype & 0xFF
        return {6: "armv6", 9: "armv7", 10: "armv7f", 11: "armv7s", 12: "armv7k", 13: "armv8"}.get(sub, "arm")
    if cpu_type == CPU_TYPE_ARM64:
        return "arm64e" if (cpu_subtype & 0xFF) == 2 else "arm64"
    if cpu_type == CPU_TYPE_ARM64_32:
        return "arm64_32"
    return f"cpu-{cpu_type:#x}"


def parse_thin_macho(blob: bytes, total_size: int) -> MachoLayout:
    result = MachoLayout()
    if len(blob) < 4:
        raise SINFError("Mach-O header is truncated")
    magic = le32(blob[:4])
    if magic == MH_MAGIC_32:
        header_size = 28
    elif magic == MH_MAGIC_64:
        header_size = 32
    else:
        raise SINFError("expected thin little-endian Mach-O")
    if len(blob) < header_size or total_size < header_size:
        raise SINFError("Mach-O header is truncated")
    result.cpu_type = le32(blob[4:8])
    result.cpu_subtype = le32(blob[8:12])
    ncmds = le32(blob[16:20])
    commands_size = le32(blob[20:24])
    commands_end = header_size + commands_size
    if commands_end < header_size or commands_end > len(blob) or commands_end > total_size:
        raise SINFError("Mach-O load commands are truncated")
    if ncmds > commands_size // 8:
        raise SINFError("Mach-O load-command count is invalid")
    cursor = header_size
    encryption = False
    signature = False
    for _ in range(ncmds):
        if cursor + 8 > commands_end:
            raise SINFError("Mach-O load command header is truncated")
        command = le32(blob[cursor:cursor + 4])
        size = le32(blob[cursor + 4:cursor + 8])
        if size < 8 or cursor + size > commands_end:
            raise SINFError("Mach-O load command has invalid size")
        if command in (LC_SEGMENT, LC_SEGMENT_64):
            segment_header_size, section_size, section_count_offset = 56, 68, 48
            section_file_offset, section_byte_size, section_flags_offset = 40, 36, 56
            if command == LC_SEGMENT_64:
                segment_header_size, section_size, section_count_offset = 72, 80, 64
                section_file_offset, section_byte_size, section_flags_offset = 48, 40, 64
            if size < segment_header_size:
                raise SINFError("Mach-O segment command is truncated")
            section_count = le32(blob[cursor + section_count_offset:cursor + section_count_offset + 4])
            if section_count > (size - segment_header_size) // section_size or segment_header_size + section_count * section_size != size:
                raise SINFError("Mach-O segment section table is invalid")
            for section_index in range(section_count):
                section_start = cursor + segment_header_size + section_index * section_size
                section = blob[section_start:section_start + section_size]
                flags = le32(section[section_flags_offset:section_flags_offset + 4])
                if flags & (SECTION_ATTR_PURE_INSTRUCTIONS | SECTION_ATTR_SOME_INSTRUCTIONS) == 0:
                    continue
                offset = le32(section[section_file_offset:section_file_offset + 4])
                if command == LC_SEGMENT_64:
                    section_bytes = le64(section[section_byte_size:section_byte_size + 8])
                else:
                    section_bytes = le32(section[section_byte_size:section_byte_size + 4])
                if section_bytes == 0:
                    continue
                if offset > total_size or section_bytes > total_size - offset:
                    raise SINFError("Mach-O instruction section exceeds file")
                candidate = {
                    "offset": offset, "size": section_bytes,
                    "section": macho_name(section[:16]), "segment": macho_name(section[16:32]), "flags": flags,
                }
                for previous in result.instruction_ranges:
                    if candidate["offset"] < previous["offset"] + previous["size"] and previous["offset"] < candidate["offset"] + candidate["size"]:
                        raise SINFError("Mach-O instruction sections overlap")
                result.instruction_ranges.append(candidate)
        elif command in (LC_ENCRYPTION_INFO, LC_ENCRYPTION_INFO_64):
            minimum = 20 if command == LC_ENCRYPTION_INFO else 24
            if size < minimum or encryption:
                raise SINFError("Mach-O encryption command is invalid")
            result.crypt_offset = le32(blob[cursor + 8:cursor + 12])
            result.crypt_size = le32(blob[cursor + 12:cursor + 16])
            result.crypt_id = le32(blob[cursor + 16:cursor + 20])
            result.crypt_id_offset = cursor + 16
            encryption = True
        elif command == LC_CODE_SIGNATURE:
            if size < 16 or signature:
                raise SINFError("Mach-O code-signature command is invalid")
            result.signature_offset = le32(blob[cursor + 8:cursor + 12])
            result.signature_size = le32(blob[cursor + 12:cursor + 16])
            signature = True
        cursor += size
    if cursor != commands_end:
        raise SINFError("Mach-O load commands do not fill header")
    if not encryption or result.crypt_id == 0:
        return result
    if (
        result.crypt_id != 1
        or (magic == MH_MAGIC_32 and result.cpu_type not in (CPU_TYPE_ARM, CPU_TYPE_ARM64_32))
        or (magic == MH_MAGIC_64 and result.cpu_type != CPU_TYPE_ARM64)
    ):
        raise SINFError("unsupported encrypted Mach-O architecture or cryptid")
    if not signature:
        raise SINFError("Mach-O has no code-signature command")
    if result.crypt_offset + result.crypt_size > total_size or result.signature_offset + result.signature_size > total_size:
        raise SINFError("Mach-O range exceeds file")
    if result.crypt_size == 0 or result.crypt_size % PAGE_BYTES != 0 or result.crypt_offset % PAGE_BYTES != 0:
        raise SINFError("Mach-O encrypted range must be nonempty and 4 KiB aligned")
    if result.crypt_offset < commands_end or result.crypt_offset + result.crypt_size > result.signature_offset:
        raise SINFError("Mach-O encrypted range overlaps headers or signature")
    return result


def is_fat_macho(blob: bytes) -> bool:
    if len(blob) < 4:
        return False
    return struct.unpack(">I", blob[:4])[0] in (FAT_MAGIC, FAT_CIGAM, FAT_MAGIC_64, FAT_CIGAM_64)


def is_known_unsupported_macho(blob: bytes) -> bool:
    if len(blob) < 4:
        return False
    return le32(blob[:4]) in (MH_CIGAM_32, MH_CIGAM_64)


def parse_macho_slices(blob: bytes, total_size: int) -> list[MachoSlice]:
    if len(blob) < 4:
        raise SINFError("Mach-O header is truncated")
    magic_le = le32(blob[:4])
    if magic_le in (MH_MAGIC_32, MH_MAGIC_64):
        layout = parse_thin_macho(blob, total_size)
        return [MachoSlice(0, total_size, layout)]
    if magic_le in (MH_CIGAM_32, MH_CIGAM_64):
        raise SINFError("big-endian thin Mach-O is unsupported")
    if not is_fat_macho(blob):
        raise SINFError("expected Mach-O image")
    if len(blob) != total_size:
        raise SINFError("universal Mach-O must be read completely")
    magic = struct.unpack(">I", blob[:4])[0]
    order = "<" if magic in (FAT_CIGAM, FAT_CIGAM_64) else ">"
    is64 = magic in (FAT_MAGIC_64, FAT_CIGAM_64)
    entry_size = 32 if is64 else 20
    if len(blob) < 8:
        raise SINFError("universal Mach-O header is truncated")
    count = struct.unpack(order + "I", blob[4:8])[0]
    if count == 0 or count > 32 or count > (len(blob) - 8) // entry_size:
        raise SINFError("universal Mach-O architecture count is invalid")
    table_end = 8 + count * entry_size
    slices: list[MachoSlice] = []
    for index in range(count):
        entry = blob[8 + index * entry_size:8 + (index + 1) * entry_size]
        cpu_type, cpu_subtype = struct.unpack(order + "II", entry[:8])
        if is64:
            offset, size = struct.unpack(order + "QQ", entry[8:24])
            align = struct.unpack(order + "I", entry[24:28])[0]
        else:
            offset, size = struct.unpack(order + "II", entry[8:16])
            align = struct.unpack(order + "I", entry[16:20])[0]
        if size == 0 or offset < table_end or offset > total_size or size > total_size - offset:
            raise SINFError(f"universal Mach-O architecture {index} has invalid bounds")
        if align > 63 or offset & ((1 << align) - 1) != 0:
            raise SINFError(f"universal Mach-O architecture {index} is misaligned")
        for previous in slices:
            if offset < previous.offset + previous.size and previous.offset < offset + size:
                raise SINFError("universal Mach-O architectures overlap")
        try:
            layout = parse_thin_macho(blob[offset:offset + size], size)
        except SINFError as exc:
            raise SINFError(f"universal Mach-O architecture {index}: {exc}") from exc
        if layout.cpu_type != cpu_type or layout.cpu_subtype != cpu_subtype:
            raise SINFError(f"universal Mach-O architecture {index} does not match its slice")
        slices.append(MachoSlice(offset, size, layout))
    return slices


def hash_code_page(hash_type: int, payload: bytes) -> bytes:
    if hash_type == 1:
        return hashlib.sha1(payload).digest()
    if hash_type in (2, 3):
        return hashlib.sha256(payload).digest()
    if hash_type == 4:
        return hashlib.sha384(payload).digest()
    raise SINFError(f"unsupported CodeDirectory hash type {hash_type}")


def audit_code_directories_mode(executable: bytes, layout: MachoLayout, pre_encryption: bool) -> list[dict[str, Any]]:
    signature_end = layout.signature_offset + layout.signature_size
    crypt_end = layout.crypt_offset + layout.crypt_size
    if signature_end > len(executable) or crypt_end > len(executable) or layout.crypt_size == 0:
        raise SINFError("invalid Mach-O audit ranges")
    sig = executable[layout.signature_offset:signature_end]
    if len(sig) < 12 or be32(sig[:4]) != CS_MAGIC_EMBEDDED_SIGNATURE:
        raise SINFError("invalid embedded signature")
    total, count = be32(sig[4:8]), be32(sig[8:12])
    if total > len(sig) or 12 + count * 8 > total:
        raise SINFError("invalid embedded signature geometry")
    reports: list[dict[str, Any]] = []
    directories = 0
    for i in range(count):
        offset = be32(sig[16 + i * 8:20 + i * 8])
        if offset + 8 > total:
            raise SINFError("signature item exceeds superblob")
        magic, length = be32(sig[offset:offset + 4]), be32(sig[offset + 4:offset + 8])
        if length < 8 or offset + length > total:
            raise SINFError("signature item has invalid length")
        if magic != CS_MAGIC_CODE_DIRECTORY:
            continue
        directories += 1
        directory = sig[offset:offset + length]
        if len(directory) < 44:
            raise SINFError("CodeDirectory is truncated")
        version = be32(directory[8:12])
        header_size = 44
        if version >= 0x20100:
            header_size = 48
            if len(directory) < header_size or be32(directory[44:48]) != 0:
                raise SINFError("truncated or unsupported scattered CodeDirectory")
        if version >= 0x20200:
            header_size = 52
        if version >= 0x20300:
            header_size = 64
        if version >= 0x20400:
            header_size = 88
        if version >= 0x20500:
            header_size = 96
        if version >= 0x20600:
            header_size = 108
        if len(directory) < header_size:
            raise SINFError("extended CodeDirectory is truncated")
        code_limit = be32(directory[32:36])
        if version >= 0x20300:
            if code_limit == 0:
                code_limit = struct.unpack(">Q", directory[56:64])[0]
        hash_offset = be32(directory[16:20])
        code_slots = be32(directory[28:32])
        hash_size = directory[36]
        hash_type = directory[37]
        shift = directory[39]
        expected_size = {1: 20, 2: 32, 3: 20, 4: 48}.get(hash_type, 0)
        if expected_size == 0 or hash_size != expected_size or shift > 30:
            raise SINFError("CodeDirectory geometry is invalid")
        if code_limit < crypt_end or code_limit > len(executable):
            raise SINFError("CodeDirectory does not cover encrypted range")
        page_size = (1 << shift) if shift else code_limit
        first_slot = layout.crypt_offset // page_size
        last_slot = (crypt_end + page_size - 1) // page_size
        slots = last_slot - first_slot
        if (
            code_slots != (code_limit + page_size - 1) // page_size
            or last_slot > code_slots
            or hash_offset < header_size
            or hash_offset + code_slots * hash_size > len(directory)
        ):
            raise SINFError("CodeDirectory table is truncated")
        if pre_encryption:
            if version < 0x20500:
                continue
            pre_offset = be32(directory[92:96])
            if pre_offset == 0:
                continue
            if (
                pre_offset < header_size or pre_offset > len(directory)
                or code_slots * hash_size > len(directory) - pre_offset
            ):
                raise SINFError("CodeDirectory pre-encryption table is invalid or truncated")
            hash_offset = pre_offset
        matched = 0
        for slot in range(first_slot, last_slot):
            start = slot * page_size
            end = min(start + page_size, code_limit)
            actual = hash_code_page(hash_type, executable[start:end])
            expected = directory[hash_offset + slot * hash_size:hash_offset + (slot + 1) * hash_size]
            if actual[:hash_size] == expected:
                matched += 1
        reports.append({
            "hash_type": hash_type, "hash_size": hash_size, "page_size": page_size,
            "first_slot": first_slot, "slot_count": slots, "matched_slots": matched,
        })
    if directories == 0:
        raise SINFError("embedded signature contains no CodeDirectory")
    return reports


def audit_code_directories(executable: bytes, layout: MachoLayout) -> list[dict[str, Any]]:
    return audit_code_directories_mode(executable, layout, False)


def audit_pre_encryption_code_directories(executable: bytes, layout: MachoLayout) -> list[dict[str, Any]]:
    return audit_code_directories_mode(executable, layout, True)


FAIRPLAY_CA_MODULUS_HEX = (
    "b2673c5d2ae78ff277cfef31bcd104fdea9fd08629900aa3ff644aef69f40ab9"
    "efc4c463ca3a2d213d528c238929aadb17dccb28c469cd7224c210c1f4781d31"
    "16c5e6ea191d2a33be80abdc1148062a1f0e6181cd799a5d12f48490c87cf678"
    "9b52f8faf1886e1072f85dcb88ecb6551497a44d0bc14f276799a6a4b3d7daad"
)
FAIRPLAY_CA_N = int(FAIRPLAY_CA_MODULUS_HEX, 16)

OID_CN = "2.5.4.3"
OID_O = "2.5.4.10"
OID_OU = "2.5.4.11"
OID_BASIC_CONSTRAINTS = "2.5.29.19"
OID_RSA_ENCRYPTION = "1.2.840.113549.1.1.1"
OID_SHA1_WITH_RSA = "1.2.840.113549.1.1.5"


class DERError(Exception):
    pass


def der_read(data: bytes, offset: int) -> tuple[int, int, int, int]:
    """Return (tag, content_start, content_end, next_offset)."""
    if offset >= len(data):
        raise DERError("DER is truncated")
    tag = data[offset]
    offset += 1
    if offset >= len(data):
        raise DERError("DER length is truncated")
    first = data[offset]
    offset += 1
    if first & 0x80:
        count = first & 0x7F
        if count == 0 or count > 8 or offset + count > len(data):
            raise DERError("unsupported DER length")
        length = int.from_bytes(data[offset:offset + count], "big")
        offset += count
    else:
        length = first
    end = offset + length
    if end > len(data):
        raise DERError("DER content exceeds input")
    return tag, offset, end, end


def der_children(data: bytes, start: int, end: int) -> list[tuple[int, int, int, int]]:
    children = []
    cursor = start
    while cursor < end:
        item = der_read(data, cursor)
        if item[3] > end:
            raise DERError("DER child exceeds parent")
        children.append(item)
        cursor = item[3]
    if cursor != end:
        raise DERError("DER children do not fill parent")
    return children


def der_oid(data: bytes, start: int, end: int) -> str:
    if start >= end:
        raise DERError("empty OID")
    first = data[start]
    values = [first // 40, first % 40]
    value = 0
    for byte in data[start + 1:end]:
        value = (value << 7) | (byte & 0x7F)
        if not byte & 0x80:
            values.append(value)
            value = 0
    if data[end - 1] & 0x80:
        raise DERError("truncated OID")
    return ".".join(str(v) for v in values)


def der_int(data: bytes, start: int, end: int) -> int:
    if start == end:
        raise DERError("empty INTEGER")
    return int.from_bytes(data[start:end], "big", signed=False)


def parse_x509_name(data: bytes, start: int, end: int) -> dict[str, list[str]]:
    attributes: dict[str, list[str]] = {}
    for rdn in der_children(data, start, end):
        if rdn[0] != 0x31:
            raise DERError("expected SET in Name")
        for atv in der_children(data, rdn[1], rdn[2]):
            if atv[0] != 0x30:
                raise DERError("expected SEQUENCE in RDN")
            parts = der_children(data, atv[1], atv[2])
            if len(parts) != 2 or parts[0][0] != 0x06:
                raise DERError("invalid AttributeTypeAndValue")
            oid = der_oid(data, parts[0][1], parts[0][2])
            raw = data[parts[1][1]:parts[1][2]]
            if parts[1][0] in (0x0C, 0x13, 0x16, 0x14, 0x1A):
                value = raw.decode("utf-8", "replace")
            elif parts[1][0] == 0x1E:
                value = raw.decode("utf-16-be", "replace")
            else:
                value = raw.decode("utf-8", "replace")
            attributes.setdefault(oid, []).append(value)
    return attributes


@dataclass
class ParsedCertificate:
    tbs_raw: bytes
    signature_algorithm_oid: str
    signature: bytes
    issuer: dict[str, list[str]]
    subject: dict[str, list[str]]
    public_modulus: int
    public_exponent: int
    is_ca: bool


def parse_x509_certificate(certificate: bytes) -> ParsedCertificate:
    tag, cs, ce, next_off = der_read(certificate, 0)
    if tag != 0x30:
        raise DERError("certificate is not a SEQUENCE")
    top = der_children(certificate, cs, ce)
    if len(top) != 3 or top[0][0] != 0x30 or top[1][0] != 0x30 or top[2][0] != 0x03:
        raise DERError("certificate structure is invalid")
    tbs_item = top[0]
    tbs_raw = certificate[cs:top[0][3]]
    sig_alg_children = der_children(certificate, top[1][1], top[1][2])
    if not sig_alg_children or sig_alg_children[0][0] != 0x06:
        raise DERError("signature algorithm is invalid")
    signature_alg_oid = der_oid(certificate, sig_alg_children[0][1], sig_alg_children[0][2])
    signature = certificate[top[2][1] + 1:top[2][2]]
    if certificate[top[2][1]] != 0:
        raise DERError("signature BIT STRING has unused bits")

    tbs_children = der_children(certificate, tbs_item[1], tbs_item[2])
    index = 0
    if tbs_children and tbs_children[0][0] == 0xA0:
        index = 1
    if len(tbs_children) < index + 6:
        raise DERError("TBSCertificate is truncated")
    serial, signature_alg, issuer, validity, subject, spki = tbs_children[index:index + 6]
    issuer_name = parse_x509_name(certificate, issuer[1], issuer[2])
    subject_name = parse_x509_name(certificate, subject[1], subject[2])

    spki_children = der_children(certificate, spki[1], spki[2])
    if len(spki_children) != 2 or spki_children[0][0] != 0x30 or spki_children[1][0] != 0x03:
        raise DERError("SubjectPublicKeyInfo is invalid")
    alg_children = der_children(certificate, spki_children[0][1], spki_children[0][2])
    if not alg_children or alg_children[0][0] != 0x06:
        raise DERError("SubjectPublicKeyInfo algorithm is invalid")
    public_alg = der_oid(certificate, alg_children[0][1], alg_children[0][2])
    if public_alg != OID_RSA_ENCRYPTION:
        raise DERError("FairPlay certificate public key is not RSA")
    bit_content = certificate[spki_children[1][1]:spki_children[1][2]]
    if not bit_content or bit_content[0] != 0:
        raise DERError("SubjectPublicKey BIT STRING is invalid")
    key_tag, key_cs, key_ce, key_next = der_read(bit_content, 1)
    if key_tag != 0x30 or key_next != len(bit_content):
        raise DERError("RSAPublicKey is invalid")
    key_parts = der_children(bit_content, key_cs, key_ce)
    if len(key_parts) < 2 or key_parts[0][0] != 0x02 or key_parts[1][0] != 0x02:
        raise DERError("RSAPublicKey fields are invalid")
    modulus = der_int(bit_content, key_parts[0][1], key_parts[0][2])
    exponent = der_int(bit_content, key_parts[1][1], key_parts[1][2])

    is_ca = False
    for child in tbs_children[index + 6:]:
        if child[0] != 0xA3:
            continue
        ext_seq_tag, ext_cs, ext_ce, _ = der_read(certificate, child[1])
        if ext_seq_tag != 0x30:
            raise DERError("extensions are invalid")
        for ext in der_children(certificate, ext_cs, ext_ce):
            if ext[0] != 0x30:
                raise DERError("extension is invalid")
            fields = der_children(certificate, ext[1], ext[2])
            if len(fields) < 2 or fields[0][0] != 0x06:
                raise DERError("extension structure is invalid")
            oid = der_oid(certificate, fields[0][1], fields[0][2])
            value_field = fields[-1]
            if value_field[0] != 0x04:
                raise DERError("extension value is invalid")
            if oid == OID_BASIC_CONSTRAINTS:
                inner = certificate[value_field[1]:value_field[2]]
                seq_tag, seq_cs, seq_ce, _ = der_read(inner, 0)
                if seq_tag != 0x30:
                    raise DERError("basicConstraints is invalid")
                bc = der_children(inner, seq_cs, seq_ce)
                if bc and bc[0][0] == 0x01:
                    is_ca = inner[bc[0][1]:bc[0][2]] != b"\x00"
    return ParsedCertificate(
        tbs_raw=tbs_raw, signature_algorithm_oid=signature_alg_oid, signature=signature,
        issuer=issuer_name, subject=subject_name,
        public_modulus=modulus, public_exponent=exponent, is_ca=is_ca,
    )


def rsa_pkcs1v15_verify(n: int, e: int, digest: bytes, signature: bytes, hash_name: str) -> None:
    if n <= 0 or e <= 1:
        raise SINFError("invalid RSA public key")
    k = (n.bit_length() + 7) // 8
    if len(signature) != k:
        raise SINFError("RSA signature has invalid length")
    s = int.from_bytes(signature, "big")
    if s >= n:
        raise SINFError("RSA signature out of range")
    em = pow(s, e, n).to_bytes(k, "big")
    if hash_name == "sha1":
        prefix = bytes.fromhex("3021300906052b0e03021a05000414")
    elif hash_name == "sha256":
        prefix = bytes.fromhex("3031300d060960864801650304020105000420")
    else:
        raise SINFError("unsupported RSA hash")
    t = prefix + digest
    if k < len(t) + 11:
        raise SINFError("RSA key too small")
    expected = b"\x00\x01" + b"\xff" * (k - len(t) - 3) + b"\x00" + t
    if not hmac_compare(em, expected):
        raise SINFError("RSA signature verification failed")


def hmac_compare(a: bytes, b: bytes) -> bool:
    return hmac.compare_digest(a, b)


def verify_fairplay_leaf_certificate(cert: ParsedCertificate, authority_n: int, authority_e: int = 65537) -> None:
    if cert.signature_algorithm_oid != OID_SHA1_WITH_RSA or len(cert.signature) != 128:
        raise SINFError("FairPlay certificate has unsupported authority signature")
    issuer = cert.issuer
    if (
        issuer.get(OID_CN) != ["Apple FairPlay Certification Authority"]
        or issuer.get(OID_O) != ["Apple Inc."]
        or issuer.get(OID_OU) != ["Apple Certification Authority"]
    ):
        raise SINFError("FairPlay certificate has an unexpected authority")
    subject = cert.subject
    common_names = subject.get(OID_CN, [])
    if (
        subject.get(OID_O) != ["Apple Inc."]
        or subject.get(OID_OU) != ["Apple FairPlay"]
        or len(common_names) != 1
        or not (common_names[0].startswith("SINF.") or common_names[0].startswith("AP."))
        or cert.is_ca
    ):
        raise SINFError("FairPlay certificate has an unexpected subject")
    rsa_pkcs1v15_verify(authority_n, authority_e, hashlib.sha1(cert.tbs_raw).digest(), cert.signature, "sha1")


def verify_envelope(variant: int, signed_prefix: bytes, certificate_bytes: bytes, signature: bytes, authority_n: Optional[int] = None) -> None:
    if authority_n is None:
        authority_n = FAIRPLAY_CA_N
    if authority_n <= 0:
        raise SINFError("invalid FairPlay authority key")
    try:
        cert = parse_x509_certificate(certificate_bytes)
    except DERError as exc:
        raise SINFError(f"parse FairPlay certificate: {exc}") from exc
    verify_fairplay_leaf_certificate(cert, authority_n)
    if cert.public_modulus.bit_length() != 1024 or cert.public_exponent != 65537 or len(signature) != 128:
        raise SINFError("FairPlay certificate has unsupported RSA key geometry")
    if variant in (1, 3):
        digest, hash_name = hashlib.sha1(signed_prefix).digest(), "sha1"
    elif variant in (4, 5):
        digest, hash_name = hashlib.sha256(signed_prefix).digest(), "sha256"
    else:
        raise SINFError(f"FairPlay envelope variant {variant} is unsupported")
    rsa_pkcs1v15_verify(cert.public_modulus, cert.public_exponent, digest, signature, hash_name)


@dataclass
class SUPFArchitecture:
    cpu_type: int
    cpu_subtype: int
    records: list[bytes]
    signature_sha1: Optional[bytes] = None


@dataclass
class SUPF:
    variant: int
    architectures: list[SUPFArchitecture]
    universal_signature_sha1: Optional[bytes] = None

    def records_for(self, cpu_type: int, cpu_subtype: int) -> list[bytes]:
        for arch in self.architectures:
            if arch.cpu_type == cpu_type and arch.cpu_subtype == cpu_subtype:
                return arch.records
        raise SINFError(f"SUPF has no matching architecture {cpu_type:#x}/{cpu_subtype:#x}")

    def validate_signature_binding(self, executable: bytes, layout: MachoLayout) -> None:
        for arch in self.architectures:
            if arch.cpu_type == layout.cpu_type and arch.cpu_subtype == layout.cpu_subtype:
                if arch.signature_sha1 is not None:
                    validate_supf_signature_binding(executable, layout, arch.signature_sha1)
                return
        raise SINFError("SUPF signature binding has no matching architecture")

    def validate_universal_signature_binding(self, executable: bytes, slices: list[MachoSlice]) -> None:
        if self.universal_signature_sha1 is None:
            return
        digest = hashlib.sha1()
        count = 0
        for sl in slices:
            start = sl.offset + sl.layout.signature_offset
            size = sl.layout.signature_size
            slice_end = sl.offset + sl.size
            if (
                size == 0 or start < sl.offset or slice_end < sl.offset
                or start > len(executable) or size > len(executable) - start or start + size > slice_end
            ):
                raise SINFError("SUPP universal signature binding has invalid slice extent")
            digest.update(executable[start:start + size])
            count += 1
        if count == 0 or digest.digest() != self.universal_signature_sha1:
            raise SINFError("SUPP universal signature binding mismatch")


def validate_supf_signature_binding(executable: bytes, layout: MachoLayout, expected: bytes) -> None:
    start, size = layout.signature_offset, layout.signature_size
    if size == 0 or start > len(executable) or size > len(executable) - start:
        raise SINFError("SUPF signature binding has invalid signature extent")
    if hashlib.sha1(executable[start:start + size]).digest() != expected:
        raise SINFError("SUPF signature binding mismatch")


def parse_supf(blob: bytes) -> SUPF:
    if len(blob) < 12:
        raise SINFError("SUPF is truncated")
    variant = blob[0]
    if variant not in (3, 5):
        raise SINFError(f"unsupported SUPF variant {variant}")
    outer_end = 8 + be32(blob[4:8])
    if outer_end > len(blob):
        raise SINFError("SUPF outer payload exceeds file")
    count = be32(blob[8:12])
    if count == 0 or count > 32:
        raise SINFError("SUPF architecture count is invalid")
    seen: set[tuple[int, int]] = set()
    cursor = 12
    architectures: list[SUPFArchitecture] = []
    for _ in range(count):
        if cursor + 4 > outer_end:
            raise SINFError("SUPF architecture length is truncated")
        length = be32(blob[cursor:cursor + 4])
        start, end = cursor + 4, cursor + 4 + length
        if start + 8 > end or end > outer_end:
            raise SINFError("SUPF architecture has invalid geometry")
        cpu_type, cpu_subtype = be32(blob[start:start + 4]), be32(blob[start + 4:start + 8])
        ident = (cpu_type, cpu_subtype)
        if ident in seen:
            raise SINFError(f"duplicate SUPF architecture {cpu_type:#x}/{cpu_subtype:#x}")
        seen.add(ident)
        payload = start + 8
        signature_sha1 = None
        if variant == 3:
            if end - payload < 20:
                raise SINFError("SUPF signature hash is truncated")
            signature_sha1 = blob[payload:payload + 20]
            payload += 20
        if payload + 4 > end:
            raise SINFError("SUPF page count is truncated")
        pages = be32(blob[payload:payload + 4])
        keys = payload + 4
        if keys + pages * 32 != end:
            raise SINFError("SUPF page-key table has inconsistent length")
        records = [blob[keys + page * 32:keys + (page + 1) * 32] for page in range(pages)]
        architectures.append(SUPFArchitecture(cpu_type, cpu_subtype, records, signature_sha1))
        cursor = end
    if cursor != outer_end:
        raise SINFError("SUPF records do not fill outer payload")
    return SUPF(variant, architectures)


def parse_supp_with_ca(blob: bytes, authority_n: Optional[int] = None) -> tuple[int, list[bytes], Optional[bytes]]:
    if len(blob) < 8:
        raise SINFError("SUPP is truncated")
    variant = blob[0]
    if variant not in (1, 4):
        raise SINFError(f"unsupported SUPP variant {variant}")
    cursor = 4
    signature_sha1 = None
    if variant == 1:
        if len(blob) - cursor < 24:
            raise SINFError("SUPP signature hash is truncated")
        signature_sha1 = blob[cursor:cursor + 20]
        cursor += 20
    if len(blob) - cursor < 4:
        raise SINFError("SUPP page count is truncated")
    pages = be32(blob[cursor:cursor + 4])
    cursor += 4
    if pages == 0 or len(blob) - cursor < 4 + 128 or pages > (len(blob) - cursor - 4 - 128) // 32:
        raise SINFError("SUPP page records have invalid geometry")
    end = cursor + pages * 32
    signed_prefix = blob[:end]
    certificate_bytes = be32(blob[end:end + 4])
    cert_start = end + 4
    if certificate_bytes == 0 or certificate_bytes != len(blob) - cert_start - 128:
        raise SINFError("SUPP certificate and signature have invalid geometry")
    cert_end = cert_start + certificate_bytes
    try:
        verify_envelope(variant, signed_prefix, blob[cert_start:cert_end], blob[cert_end:], authority_n)
    except Exception as exc:
        raise SINFError(f"SUPP envelope: {exc}") from exc
    records = [blob[cursor + i * 32:cursor + (i + 1) * 32] for i in range(pages)]
    return variant, records, signature_sha1


def supp_architectures_for_slices(records: list[bytes], signature_sha1: Optional[bytes], slices: list[MachoSlice]) -> list[SUPFArchitecture]:
    if not slices:
        raise SINFError("SUPP has no Mach-O slices")
    page = PAGE_BYTES
    if len(slices) == 1 and slices[0].offset == 0:
        layout = slices[0].layout
        start, size = layout.crypt_offset, layout.crypt_size
        if size == 0 or start % page != 0 or size % page != 0:
            raise SINFError("SUPP encrypted range is not page aligned")
        end = start + size
        if len(records) != end // page:
            raise SINFError("SUPP record count does not match encrypted range")
        return [SUPFArchitecture(layout.cpu_type, layout.cpu_subtype, records[start // page:], signature_sha1)]
    encrypted: list[MachoSlice] = []
    last_end = 0
    seen: set[tuple[int, int]] = set()
    for sl in slices:
        layout = sl.layout
        if layout.crypt_id == 0:
            continue
        start = sl.offset + layout.crypt_offset
        end = start + layout.crypt_size
        slice_end = sl.offset + sl.size
        if (
            start < sl.offset or end < start or start % page != 0 or end % page != 0
            or slice_end < sl.offset or end > slice_end
        ):
            raise SINFError("SUPP universal encrypted range has invalid geometry")
        ident = (layout.cpu_type, layout.cpu_subtype)
        if ident in seen:
            raise SINFError(f"SUPP universal image has duplicate architecture {ident[0]:#x}/{ident[1]:#x}")
        seen.add(ident)
        encrypted.append(sl)
        last_end = max(last_end, end)
    if not encrypted or len(records) != last_end // page:
        raise SINFError("SUPP record count does not match universal encrypted ranges")
    architectures = []
    for sl in encrypted:
        layout = sl.layout
        start = (sl.offset + layout.crypt_offset) // page
        end = start + layout.crypt_size // page
        architectures.append(SUPFArchitecture(layout.cpu_type, layout.cpu_subtype, records[start:end]))
    return architectures


@dataclass
class EncryptedImage:
    member: str
    supf_member: str
    sinf_member: str
    slice_offset: int
    slice_size: int
    layout: MachoLayout
    supf_table: SUPF


@dataclass
class IPAInventory:
    path: str
    bytes: int
    sha256: str
    archive: zipfile.ZipFile
    infos: list[zipfile.ZipInfo]
    files: dict[str, zipfile.ZipInfo]
    sinf_members: list[str]
    images: list[EncryptedImage]
    supf_tables: dict[str, SUPF]
    cached_files: dict[str, bytes]


@dataclass
class IPALicense:
    material: KeyMaterial
    mask: bytes
    deriver: PageKeyDeriver


def zip_bytes(zf: zipfile.ZipFile, info: zipfile.ZipInfo) -> bytes:
    with zf.open(info, "r") as reader:
        return reader.read()


def adjacent_sinf(member: str) -> str:
    import posixpath
    return posixpath.join(posixpath.dirname(member), "SC_Info", posixpath.basename(member) + ".sinf")


def read_macho_probe(zf: zipfile.ZipFile, info: zipfile.ZipInfo) -> bytes:
    with zf.open(info, "r") as reader:
        header = reader.read(32)
        if len(header) < 4:
            return header
        magic = le32(header[:4])
        if magic in (MH_MAGIC_32, MH_MAGIC_64):
            header_bytes = 32 if magic == MH_MAGIC_64 else 28
            if len(header) < header_bytes:
                return header
            commands_bytes = le32(header[20:24])
            required = header_bytes + commands_bytes
            if required < header_bytes or required > 1024 * 1024 or required > info.file_size:
                raise SINFError("Mach-O load-command extent is invalid")
            probe = bytearray(required)
            probe[:len(header)] = header
            if required > len(header):
                rest = reader.read(required - len(header))
                if len(rest) != required - len(header):
                    raise SINFError("unexpected EOF reading Mach-O probe")
                probe[len(header):] = rest
            return bytes(probe)
        if is_fat_macho(header):
            return header + reader.read()
        return header


def macos_sinf_member(root: str, relative: str) -> str:
    import posixpath
    if relative == "" or posixpath.isabs(relative) or "\\" in relative or "\x00" in relative:
        raise SINFError(f"unsafe SINF replication path {relative!r}")
    clean = posixpath.normpath(relative)
    if clean == "//": clean = "/"
    if (
        clean != relative or clean in (".", "..") or clean.startswith("../")
        or not clean.lower().endswith(".sinf") or "/SC_Info/" not in "/" + clean
    ):
        raise SINFError(f"unsafe SINF replication path {relative!r}")
    member = posixpath.join(root, clean)
    if not member.startswith(root + "/"):
        raise SINFError(f"SINF replication path escapes its app bundle: {relative!r}")
    return member


def build_sinf_associations(zf: zipfile.ZipFile, files: dict[str, zipfile.ZipInfo]) -> dict[str, str]:
    import posixpath
    suffix = "/SC_Info/Manifest.plist"
    names = sorted(name for name in files if name.endswith(suffix))
    result: dict[str, str] = {}
    for name in names:
        root = name[:-len(suffix)]
        if (
            root == "" or root == ".." or root.startswith("../")
            or posixpath.normpath(root) != root or root.startswith("/")
            or "\\" in root or "\x00" in root
        ):
            raise SINFError(f"invalid manifest member path {name!r}")
        data = zip_bytes(zf, files[name])
        try:
            manifest = plistlib.loads(data)
        except Exception as exc:
            raise SINFError(f"parse manifest {name!r}: {exc}") from exc
        if not isinstance(manifest, dict):
            raise SINFError(f"parse manifest {name!r}: expected dictionary")
        sinf_paths = manifest.get("SinfPaths") or []
        replication_paths = manifest.get("SinfReplicationPaths") or []
        if not sinf_paths:
            raise SINFError(f'manifest "{name}" has no source SINF')
        sources = []
        seen_sources: set[str] = set()
        for relative in sinf_paths:
            if not isinstance(relative, str):
                raise SINFError(f"manifest {name!r} has an invalid SINF path")
            member = macos_sinf_member(root, relative)
            if member in seen_sources:
                raise SINFError(f'manifest "{name}" has duplicate source SINF "{member}"')
            seen_sources.add(member)
            if member not in files:
                raise SINFError(f'manifest "{name}" source SINF "{member}" is missing')
            sources.append((member, zip_bytes(zf, files[member])))
        sources.sort(key=lambda item: item[0])
        for relative in replication_paths:
            if not isinstance(relative, str) or "\x00" in relative:
                raise SINFError("SINF path contains NUL")
            target = macos_sinf_member(root, relative)
            if target in result:
                raise SINFError(f"multiple manifest mappings for SINF {target!r}")
            target_present = target in files
            target_data = zip_bytes(zf, files[target]) if target_present else b""
            selected = None
            for source_name, source_data in sources:
                if source_name == target:
                    selected = source_name
                    break
            if selected is None:
                if target_present:
                    for source_name, source_data in sources:
                        if source_data == target_data:
                            selected = source_name
                            break
                    if selected is None:
                        raise SINFError(f'manifest "{name}": target SINF "{target}" differs from every declared source')
                else:
                    for source_name, source_data in sources[1:]:
                        if source_data != sources[0][1]:
                            raise SINFError(
                                f'manifest "{name}": missing target SINF "{target}" has multiple distinct declared sources'
                            )
                    selected = sources[0][0]
            result[target] = selected
    return result


def select_supf(zf: zipfile.ZipFile, files: dict[str, zipfile.ZipInfo], member: str) -> tuple[str, SUPF]:
    import posixpath
    base = posixpath.join(posixpath.dirname(member), "SC_Info", posixpath.basename(member))
    names = (base + ".supf", base + ".v5.supf")
    parsed: list[Optional[SUPF]] = [None, None]
    present = [False, False]
    empty_legacy = False
    for i, name in enumerate(names):
        if name not in files:
            continue
        data = zip_bytes(zf, files[name])
        if len(data) == 0 and i == 0:
            empty_legacy = True
            continue
        try:
            parsed[i] = parse_supf(data)
        except Exception as exc:
            raise SINFError(f"invalid SUPF {name!r}: {exc}") from exc
        expected = 3 if i == 0 else 5
        if parsed[i].variant != expected:
            raise SINFError(f"SUPF {name!r} has variant {parsed[i].variant}, expected {expected}")
        present[i] = True
    if empty_legacy and not present[1]:
        raise SINFError("empty legacy SUPF requires valid v5 SUPF")
    if not present[0] and not present[1]:
        raise SINFError(f"encrypted Mach-O {member!r} has no adjacent SUPF")
    if present[0] and present[1]:
        old, new = parsed[0], parsed[1]
        if len(old.architectures) != len(new.architectures):
            raise SINFError("SUPF variants have different architecture sets")
        old_map = {(a.cpu_type, a.cpu_subtype): a for a in old.architectures}
        for arch in new.architectures:
            previous = old_map.get((arch.cpu_type, arch.cpu_subtype))
            if previous is None or len(arch.records) != len(previous.records):
                raise SINFError("SUPF variants have different architecture sets or page counts")
            if arch.records != previous.records:
                raise SINFError("SUPF variants have different page records")
            arch.signature_sha1 = previous.signature_sha1
    chosen = 1 if present[1] else 0
    return names[chosen], parsed[chosen]


def select_image_key_table(zf: zipfile.ZipFile, files: dict[str, zipfile.ZipInfo], member: str, slices: list[MachoSlice], authority_n: Optional[int] = None) -> tuple[str, SUPF]:
    import posixpath
    base = posixpath.join(posixpath.dirname(member), "SC_Info", posixpath.basename(member))
    if base + ".supf" in files or base + ".v5.supf" in files:
        return select_supf(zf, files, member)
    names = (base + ".supp", base + ".v4.supp")
    tables: list[Optional[tuple[int, list[bytes], Optional[bytes]]]] = [None, None]
    present = [False, False]
    for i, name in enumerate(names):
        if name not in files:
            continue
        data = zip_bytes(zf, files[name])
        try:
            tables[i] = parse_supp_with_ca(data, authority_n)
        except Exception as exc:
            raise SINFError(f"{name}: {exc}") from exc
        expected = 1 if i == 0 else 4
        if tables[i][0] != expected:
            raise SINFError(f"SUPP {name!r} has unexpected variant")
        present[i] = True
    if not present[0] and not present[1]:
        raise SINFError(f"encrypted Mach-O {member!r} has no adjacent SUPF or SUPP")
    if present[0] and present[1]:
        if len(tables[0][1]) != len(tables[1][1]):
            raise SINFError("SUPP variants have different page counts")
        if tables[0][1] != tables[1][1]:
            raise SINFError("SUPP variants have different page records")
        tables[1] = (tables[1][0], tables[1][1], tables[0][2])
    chosen = 1 if present[1] else 0
    variant, records, signature_sha1 = tables[chosen]
    architectures = supp_architectures_for_slices(records, signature_sha1, slices)
    selected = SUPF(variant, architectures)
    if (len(slices) != 1 or slices[0].offset != 0) and signature_sha1 is not None:
        selected.universal_signature_sha1 = signature_sha1
    return names[chosen], selected


def file_sha256(path: str) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        while True:
            chunk = handle.read(1 << 20)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def open_ipa_inventory(path: str) -> IPAInventory:
    absolute = os.path.abspath(path)
    state = os.stat(absolute)
    sha = file_sha256(absolute)
    try:
        archive = zipfile.ZipFile(absolute, "r")
    except Exception as exc:
        raise SINFError(f"open IPA zip: {exc}") from exc
    files: dict[str, zipfile.ZipInfo] = {}
    infos: list[zipfile.ZipInfo] = []
    sinf_members: list[str] = []
    try:
        for info in archive.infolist():
            if info.filename in files:
                previous = files[info.filename]
                if (
                    info.filename.endswith("/") and previous.is_dir() and info.is_dir()
                    and previous.file_size == 0 and info.file_size == 0
                ):
                    continue
                raise SINFError(f'duplicate IPA member "{info.filename}"')
            files[info.filename] = info
            infos.append(info)
            if info.filename.endswith(".sinf"):
                sinf_members.append(info.filename)
        associations = build_sinf_associations(archive, files)
        images: list[EncryptedImage] = []
        supf_tables: dict[str, SUPF] = {}
        cached_files: dict[str, bytes] = {}
        for info in infos:
            if info.is_dir():
                continue
            try:
                probe = read_macho_probe(archive, info)
            except Exception as exc:
                raise SINFError(f"{info.filename}: {exc}") from exc
            if len(probe) < 4:
                continue
            magic = le32(probe[:4])
            if magic not in (MH_MAGIC_32, MH_MAGIC_64) and not is_fat_macho(probe):
                if not is_known_unsupported_macho(probe):
                    continue
                raise SINFError(
                    f"{info.filename}: unsupported Mach-O format; cannot establish complete encryption inventory"
                )
            try:
                slices = parse_macho_slices(probe, info.file_size)
            except Exception as exc:
                raise SINFError(f"{info.filename}: {exc}") from exc
            encrypted = [sl for sl in slices if sl.layout.crypt_id != 0]
            if not encrypted:
                continue
            if is_fat_macho(probe):
                cached_files[info.filename] = probe
            supf_member, table = select_image_key_table(archive, files, info.filename, slices)
            try:
                table.validate_universal_signature_binding(probe, slices)
            except Exception as exc:
                raise SINFError(f"{info.filename}: {exc}") from exc
            target_sinf = adjacent_sinf(info.filename)
            sinf_member = associations.get(target_sinf, "")
            if not sinf_member and target_sinf in files:
                sinf_member = target_sinf
            if not sinf_member:
                raise SINFError(f'encrypted Mach-O "{info.filename}" has no declared or adjacent SINF')
            supf_tables[supf_member] = table
            for sl in encrypted:
                try:
                    records = table.records_for(sl.layout.cpu_type, sl.layout.cpu_subtype)
                except Exception as exc:
                    raise SINFError(f"{info.filename}: {exc}") from exc
                if len(records) != sl.layout.crypt_size // PAGE_BYTES:
                    raise SINFError(
                        f"{info.filename}: SUPF page count mismatch for architecture "
                        f"{sl.layout.cpu_type:#x}/{sl.layout.cpu_subtype:#x}"
                    )
                images.append(EncryptedImage(
                    info.filename, supf_member, sinf_member, sl.offset, sl.size, sl.layout, table,
                ))
        if not images:
            raise SINFError("IPA contains no supported encrypted Mach-O images")
        return IPAInventory(
            path=absolute, bytes=state.st_size, sha256=sha, archive=archive, infos=infos,
            files=files, sinf_members=sinf_members, images=images,
            supf_tables=supf_tables, cached_files=cached_files,
        )
    except Exception:
        archive.close()
        raise


def resolve_ipa_licenses(inventory: IPAInventory, model_path: str) -> tuple[dict[str, IPALicense], list[dict[str, Any]]]:
    resolve = resolve_logical_key
    if model_path:
        if os.path.isdir(model_path):
            packs = read_enrollment_model_registry(model_path)
            resolve = lambda sinf: resolve_logical_key_with_models(sinf, packs)
        else:
            pack = read_enrollment_model(model_path)
            resolve = lambda sinf: resolve_logical_key_with_model(sinf, pack)
    licenses: dict[str, IPALicense] = {}
    reports: list[dict[str, Any]] = []
    for image in inventory.images:
        if image.sinf_member in licenses:
            continue
        info = inventory.files.get(image.sinf_member)
        if info is None:
            raise SINFError(f"missing inventoried SINF {image.sinf_member!r}")
        sinf = zip_bytes(inventory.archive, info)
        material = resolve(sinf)
        sinf_hash = sha256_hex(sinf)
        material.evidence["request_ipa_sha256"] = inventory.sha256
        material.evidence["request_sinf_sha256"] = sinf_hash
        mask = app_mask_from_logical_key(material.logical_key)
        licenses[image.sinf_member] = IPALicense(material, mask, PageKeyDeriver(mask))
        provider = material.evidence.get("provider_kind") or "unknown"
        model = material.evidence.get("model_name") or "unknown"
        reports.append({
            "member": image.sinf_member, "provider": provider, "model_build": model,
            "logical_key_sha256": sha256_hex(material.logical_key), "oracle": material.evidence,
        })
    return licenses, reports


def decrypt_pages_in_place(output: bytearray, image: EncryptedImage, records: list[bytes], deriver: PageKeyDeriver) -> list[bytes]:
    start = image.layout.crypt_offset
    end = start + image.layout.crypt_size
    if start < 0 or end < start or end > len(output) or len(records) * PAGE_BYTES != image.layout.crypt_size:
        raise SINFError(f"{image.member}: encrypted page geometry changed")
    keys: list[bytes] = []
    for index, record in enumerate(records):
        key = deriver.page_key(record[:16], image.slice_offset + image.layout.crypt_offset + index * PAGE_BYTES)
        keys.append(key)
        page_start = start + index * PAGE_BYTES
        page = bytes(output[page_start:page_start + PAGE_BYTES])
        output[page_start:page_start + PAGE_BYTES] = aes_cbc_decrypt(page, key, record[16:])
    return keys


def decrypt_image(output: bytearray, image: EncryptedImage, records: list[bytes], mask: bytes, deriver: PageKeyDeriver) -> dict[str, Any]:
    if image.layout.crypt_id != 1:
        raise SINFError(f"{image.member}: expected cryptid 1")
    start = image.layout.crypt_offset
    end = start + image.layout.crypt_size
    ident_offset = image.layout.crypt_id_offset
    if ident_offset < 0 or ident_offset + 4 > start or start < 0 or end < start or end > len(output):
        raise SINFError(f"{image.member}: invalid FairPlay mutation ranges")
    encrypted_digest = sha256_hex(bytes(output))
    prefix_digest = hashlib.sha256(bytes(output[:ident_offset])).digest()
    header_digest = hashlib.sha256(bytes(output[ident_offset + 4:start])).digest()
    suffix_digest = hashlib.sha256(bytes(output[end:])).digest()
    if image.supf_table is not None:
        try:
            image.supf_table.validate_signature_binding(bytes(output), image.layout)
        except Exception as exc:
            raise SINFError(f"{image.member}: {exc}") from exc
    try:
        audits = audit_code_directories(bytes(output), image.layout)
    except Exception as exc:
        raise SINFError(str(exc)) from exc
    for audit in audits:
        if audit["matched_slots"] != audit["slot_count"]:
            raise SINFError(f"{image.member}: encrypted source fails CodeDirectory")
    keys = decrypt_pages_in_place(output, image, records, deriver)
    keys_hash = hashlib.sha256(b"".join(keys)).hexdigest()
    output[ident_offset:ident_offset + 4] = struct.pack("<I", 0)
    try:
        plaintext_audits = audit_pre_encryption_code_directories(bytes(output), image.layout)
    except Exception as exc:
        raise SINFError(f"{image.member}: validate plaintext hashes: {exc}") from exc
    for audit in plaintext_audits:
        if audit["matched_slots"] != audit["slot_count"]:
            raise SINFError(
                f"{image.member}: plaintext page hash mismatch ({audit['matched_slots']}/{audit['slot_count']})"
            )
    if (
        hashlib.sha256(bytes(output[:ident_offset])).digest() != prefix_digest
        or hashlib.sha256(bytes(output[ident_offset + 4:start])).digest() != header_digest
        or hashlib.sha256(bytes(output[end:])).digest() != suffix_digest
    ):
        raise SINFError(f"{image.member}: mutation escaped FairPlay range")
    validation = (
        "code-directory-pre-encryption-hashes" if plaintext_audits else "unavailable-no-pre-encryption-hashes"
    )
    decrypted_digest = sha256_hex(bytes(output))
    return {
        "member": image.member,
        "sinf_member": image.sinf_member,
        "supf_member": image.supf_member,
        "architecture": macho_architecture(image.layout.cpu_type, image.layout.cpu_subtype),
        "cpu_type": image.layout.cpu_type,
        "cpu_subtype": image.layout.cpu_subtype,
        "slice_offset": image.slice_offset,
        "slice_size": image.slice_size,
        "encrypted_sha256": encrypted_digest,
        "decrypted_sha256": decrypted_digest,
        "cryptoff": image.layout.crypt_offset,
        "cryptsize": image.layout.crypt_size,
        "pages": len(records),
        "first_plaintext_page_sha256": sha256_hex(bytes(output[start:start + PAGE_BYTES])),
        "plaintext_validation": validation,
        "pre_encryption_code_directories": plaintext_audits,
        "ordered_page_keys_sha256": keys_hash,
        "app_mask_sha256": sha256_hex(mask),
        "code_directories": audits,
        "cryptid_before": 1,
        "cryptid_after": 0,
        "exact_mutation_scope": True,
    }


def validate_inventoried_images(blob: bytes, images: list[EncryptedImage]) -> None:
    if not images:
        raise SINFError("encrypted image inventory is empty")
    slices = parse_macho_slices(blob, len(blob))
    encrypted = [sl for sl in slices if sl.layout.crypt_id != 0]
    if len(encrypted) != len(images):
        raise SINFError("encrypted slice inventory changed")
    for index, (sl, image) in enumerate(zip(encrypted, images)):
        if sl.offset != image.slice_offset or sl.size != image.slice_size or not same_macho_layout(sl.layout, image.layout):
            raise SINFError(f"encrypted slice {index} changed after inventory")


STORE_METADATA_ACCOUNT_KEYS = (
    "apple-id", "appleId", "AppleID", "userName", "UserName",
    "purchaserID", "DSPersonID", "dsPersonId", "AltDSID", "altDsid", "FamilyID", "familyId",
)
STORE_METADATA_MEMBER = "iTunesMetadata.plist"
MAX_STORE_METADATA_BYTES = 16 << 20


def is_license_member(name: str) -> bool:
    return any(part.lower() == "sc_info" for part in name.rstrip("/").split("/"))


def scrub_store_metadata(data: bytes) -> tuple[bytes, int]:
    if len(data) > MAX_STORE_METADATA_BYTES:
        raise SINFError(f"{STORE_METADATA_MEMBER} exceeds the {MAX_STORE_METADATA_BYTES}-byte metadata limit")
    fmt = plistlib.FMT_BINARY if data[:6] == b"bplist" else plistlib.FMT_XML
    try:
        metadata = plistlib.loads(data)
    except Exception as exc:
        raise SINFError(f"{STORE_METADATA_MEMBER}: {exc}") from exc
    if not isinstance(metadata, dict):
        raise SINFError(f"{STORE_METADATA_MEMBER}: expected dictionary")
    removed = 0
    for key in STORE_METADATA_ACCOUNT_KEYS:
        if key in metadata:
            del metadata[key]
            removed += 1
    download = metadata.get("com.apple.iTunesStore.downloadInfo")
    if isinstance(download, dict) and "accountInfo" in download:
        del download["accountInfo"]
        removed += 1
    try:
        return plistlib.dumps(metadata, fmt=fmt, sort_keys=True), removed
    except Exception as exc:
        raise SINFError(f"{STORE_METADATA_MEMBER}: {exc}") from exc


def clone_zipinfo(info: zipfile.ZipInfo) -> zipfile.ZipInfo:
    zi = zipfile.ZipInfo(info.filename, date_time=info.date_time)
    zi.compress_type = info.compress_type
    zi.external_attr = info.external_attr
    zi.internal_attr = info.internal_attr
    zi.create_system = info.create_system
    zi.comment = info.comment
    return zi


def canonical_path(name: str) -> str:
    if not name:
        raise SINFError("FairPlay file path is empty")
    absolute = os.path.abspath(name)
    if os.path.lexists(absolute) and os.path.islink(absolute) and not os.path.exists(absolute):
        raise SINFError(f"dangling symlink: {absolute}")
    return os.path.realpath(absolute)


def paths_alias(left: str, right: str) -> bool:
    if left == right:
        return True
    if sys.platform == "darwin" and left.lower() == right.lower():
        return True
    try:
        return os.path.samefile(left, right)
    except OSError:
        return False


def validate_decrypt_paths(options: dict[str, Any]) -> dict[str, Any]:
    options = dict(options)
    input_path = canonical_path(options["input"])
    if not os.path.isfile(input_path):
        raise SINFError(f"FairPlay input must be a regular file: {input_path}")
    options["input"] = input_path
    inputs = [input_path]
    model = options.get("model") or ""
    if model:
        model_path = canonical_path(model)
        if not os.path.isfile(model_path) and not os.path.isdir(model_path):
            raise SINFError(f"FairPlay enrollment model must be a regular file or directory: {model_path}")
        options["model"] = model_path
        inputs.append(model_path)
    for key in ("output", "report"):
        name = options[key]
        if os.path.lexists(name):
            info = os.lstat(name)
            if not stat.S_ISREG(info.st_mode):
                raise SINFError(f"FairPlay destination must be a regular file, not a symlink or directory: {name}")
        resolved = canonical_path(name)
        for item in inputs:
            if paths_alias(resolved, item):
                raise SINFError(f"refusing to overwrite FairPlay input or private state: {resolved}")
        if os.path.lexists(name) and not options.get("force"):
            raise SINFError(f"refusing to replace {resolved}")
        options[key] = resolved
    if paths_alias(options["output"], options["report"]):
        raise SINFError("FairPlay output and report paths must be distinct")
    return options


def publish_staged_files(staged: list[tuple[str, str]], force: bool) -> None:
    backups: list[tuple[str, str]] = []
    published: list[tuple[str, str, bool]] = []
    try:
        for temporary, destination in staged:
            backup = ""
            if force and os.path.lexists(destination):
                info = os.lstat(destination)
                if not stat.S_ISREG(info.st_mode):
                    raise SINFError(f"refusing to replace non-regular destination {destination}")
                backup_dir = tempfile.mkdtemp(prefix=".fairplay-backup-", dir=os.path.dirname(destination))
                backup = os.path.join(backup_dir, "previous")
                os.link(destination, backup)
                os.replace(temporary, destination)
                backups.append((backup, backup_dir))
                published.append((destination, backup, True))
            else:
                os.link(temporary, destination)
                os.unlink(temporary)
                published.append((destination, "", False))
        for backup, backup_dir in backups:
            try:
                os.unlink(backup)
            except OSError:
                pass
            try:
                os.rmdir(backup_dir)
            except OSError:
                pass
    except Exception as exc:
        for destination, backup, had_backup in reversed(published):
            try:
                if had_backup and backup:
                    os.replace(backup, destination)
                elif os.path.lexists(destination):
                    os.unlink(destination)
            except OSError:
                pass
        raise SINFError(f"publish output: {exc}") from exc




def stage_private_json(path: str, value: Any) -> str:
    parent = os.path.dirname(path) or "."
    fd, name = tempfile.mkstemp(prefix=".fairplay-", suffix=".json", dir=parent)
    os.chmod(name, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(value, handle, indent=2, ensure_ascii=False)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        return name
    except Exception:
        try:
            os.unlink(name)
        except OSError:
            pass
        raise


def decrypt_ipa(options: dict[str, Any]) -> dict[str, Any]:
    if sys.platform not in ("darwin", "linux"):
        raise SINFError(
            f"FairPlay decryption is supported only on macOS and Linux; private-state permission validation is unavailable on {sys.platform}"
        )
    options = validate_decrypt_paths(options)
    for key in ("output", "report"):
        parent = os.path.dirname(options[key])
        if parent:
            os.makedirs(parent, mode=0o700, exist_ok=True)
    inventory = open_ipa_inventory(options["input"])
    temp_name = ""
    report_temp = ""
    try:
        licenses, license_reports = resolve_ipa_licenses(inventory, options.get("model") or "")
        key_hashes: dict[str, str] = {}
        shared_key_hash = provider_name = model_name = ""
        for index, license_report in enumerate(license_reports):
            key_hashes[license_report["member"]] = license_report["logical_key_sha256"]
            if index == 0:
                shared_key_hash = license_report["logical_key_sha256"]
                provider_name = license_report["provider"]
                model_name = license_report["model_build"]
                continue
            if shared_key_hash != license_report["logical_key_sha256"]:
                shared_key_hash = ""
            if provider_name != license_report["provider"]:
                provider_name = "multiple"
            if model_name != license_report["model_build"]:
                model_name = "multiple"
        oracle: dict[str, Any] = {"request_ipa_sha256": inventory.sha256}
        if len(license_reports) == 1:
            oracle = license_reports[0]["oracle"]

        image_map: dict[str, list[EncryptedImage]] = {}
        for image in inventory.images:
            image_map.setdefault(image.member, []).append(image)

        temp_dir = os.path.dirname(options["output"]) or "."
        fd, temp_name = tempfile.mkstemp(prefix=".fairplay-", suffix=".ipa", dir=temp_dir)
        os.chmod(temp_name, 0o600)
        output_hasher = hashlib.sha256()

        raw_file = os.fdopen(fd, "wb")

        class HashingWriter:
            def __init__(self, fileobj):
                self.fileobj = fileobj
            def write(self, data):
                data = bytes(data)
                output_hasher.update(data)
                return self.fileobj.write(data)
            def flush(self):
                self.fileobj.flush()

        zip_out = zipfile.ZipFile(HashingWriter(raw_file), "w", allowZip64=True)
        image_reports: list[dict[str, Any]] = []
        pages = 0
        strip = bool(options.get("strip_account_data"))
        removed_license_files = 0
        removed_metadata_fields = 0
        seen_directories: set[str] = set()
        try:
            for info in inventory.infos:
                if info.is_dir():
                    if info.filename in seen_directories:
                        continue
                    seen_directories.add(info.filename)
                name = info.filename
                if strip:
                    if is_license_member(name):
                        if not info.is_dir():
                            removed_license_files += 1
                        continue
                    if name == STORE_METADATA_MEMBER:
                        if info.file_size > MAX_STORE_METADATA_BYTES:
                            raise SINFError(
                                f"{STORE_METADATA_MEMBER} exceeds the {MAX_STORE_METADATA_BYTES}-byte metadata limit"
                            )
                        data, removed = scrub_store_metadata(zip_bytes(inventory.archive, info))
                        removed_metadata_fields += removed
                        zi = clone_zipinfo(info)
                        zi.compress_type = zipfile.ZIP_DEFLATED
                        with zip_out.open(zi, "w") as target:
                            target.write(data)
                        continue
                images = image_map.get(name)
                if not images:
                    zi = clone_zipinfo(info)
                    with inventory.archive.open(info, "r") as source, zip_out.open(zi, "w") as target:
                        shutil.copyfileobj(source, target, 1 << 20)
                    continue
                blob = inventory.cached_files.get(name)
                if blob is None:
                    blob = zip_bytes(inventory.archive, info)
                try:
                    validate_inventoried_images(blob, images)
                except Exception as exc:
                    raise SINFError(f"{name}: {exc}") from exc
                table = inventory.supf_tables.get(images[0].supf_member)
                if table is None:
                    raise SINFError(f"{name}: inventoried SUPF is unavailable")
                zi = clone_zipinfo(info)
                license = licenses[images[0].sinf_member]
                mutable = bytearray(blob)
                for image in images:
                    end = image.slice_offset + image.slice_size
                    if end < image.slice_offset or end > len(mutable):
                        raise SINFError(f"{image.member} slice changed after inventory")
                    records = table.records_for(image.layout.cpu_type, image.layout.cpu_subtype)
                    slice_buffer = bytearray(mutable[image.slice_offset:end])
                    report = decrypt_image(slice_buffer, image, records, license.mask, license.deriver)
                    mutable[image.slice_offset:end] = slice_buffer
                    image_reports.append(report)
                    pages += len(records)
                with zip_out.open(zi, "w") as target:
                    target.write(mutable)
            zip_out.close()
            raw_file.flush()
            os.fsync(raw_file.fileno())
            raw_file.close()
        except Exception:
            try:
                zip_out.close()
            except Exception:
                pass
            try:
                raw_file.close()
            except Exception:
                pass
            raise
        output_hash = output_hasher.hexdigest()
        plaintext_verified = True
        for image_report in image_reports:
            plaintext_verified = plaintext_verified and len(image_report["pre_encryption_code_directories"]) > 0
        account_data = None
        if strip:
            account_data = {
                "stripped": True,
                "removed_license_files": removed_license_files,
                "removed_metadata_fields": removed_metadata_fields,
            }
        report: dict[str, Any] = {
            "schema": "unfairplay-decryption-v2",
            "model_build": model_name,
            "input": {"path": inventory.path, "sha256": inventory.sha256, "bytes": inventory.bytes},
            "output": {"path": options["output"], "sha256": output_hash, "mode": "0600"},
            "provider": provider_name,
            "oracle": oracle,
            "licenses": license_reports,
            "encrypted_image_count": len(image_reports),
            "decrypted_page_count": pages,
            "images": image_reports,
            "complete": len(image_reports) == len(inventory.images),
            "plaintext_verified": plaintext_verified,
            "signature_verified": False,
            "warnings": [
                "Available pre-encryption hashes matched every covered encrypted-range page; images without these hashes have no plaintext hash verification. Other code pages are not covered.",
                "Apple CMS code-signature trust and SUPF certificate signatures are not authenticated by IPA decryption.",
                "CodeDirectory checks compare encrypted bytes with embedded hashes, not an authenticated Apple signature; those hashes are stale after decryption.",
                "Analysis IPA requires recursive re-signing before installation.",
            ],
        }
        if account_data is not None:
            report["account_data"] = account_data
        report_temp = stage_private_json(options["report"], report)
        validate_decrypt_paths(options)
        publish_staged_files(
            [(temp_name, options["output"]), (report_temp, options["report"])], bool(options.get("force")),
        )
        temp_name = ""
        report_temp = ""
        result: dict[str, Any] = {
            "OutputPath": options["output"],
            "OutputSHA256": output_hash,
            "ReportPath": options["report"],
            "EncryptedImages": len(image_reports),
            "DecryptedPages": pages,
            "PlaintextVerified": plaintext_verified,
            "LogicalKeySHA256": shared_key_hash,
            "LogicalKeySHA256BySINF": key_hashes,
            "AccountDataStripped": bool(strip),
            "RemovedLicenseFiles": removed_license_files if strip else 0,
            "RemovedMetadataFields": removed_metadata_fields if strip else 0,
        }
        return result
    finally:
        try:
            inventory.archive.close()
        except Exception:
            pass
        if temp_name:
            try:
                os.unlink(temp_name)
            except OSError:
                pass
        if report_temp:
            try:
                os.unlink(report_temp)
            except OSError:
                pass


outerTableLaneOffsets = [
	68, 25, 149, 106, 63, 20, 144,
	101, 58, 15, 139, 96, 53, 10,
	134, 91, 48, 5, 129, 43, 0,
]

outerFrontWord0Terms = [
	(0x6d53971b, 0x0000), (0x60022140, 0x0001), (0x224ea33b, 0x0002),
	(0x0b901081, 0x0004), (0x08921080, 0x0005), (0x7187de73, 0x0008),
	(0xffffffff, 0x000a), (0x04048228, 0x0010), (0x00480010, 0x0011),
	(0x08001080, 0x0014), (0x08401090, 0x0015), (0xddb15cc4, 0x0020),
	(0xffffffff, 0x0028), (0x10200003, 0x0040), (0x10202100, 0x0041),
	(0x00004001, 0x0044), (0x00004000, 0x0045), (0x00200008, 0x0050),
	(0x00280010, 0x0051), (0x00004000, 0x0054), (0x00004010, 0x0055),
	(0x80560608, 0x0080), (0xffffffff, 0x0100), (0x020800c0, 0x0200),
	(0x00460040, 0x0280), (0xffffffff, 0x0400), (0x00000025, 0x0800),
	(0x000000a0, 0x0a00), (0x17004000, 0x1000), (0x05000008, 0x1080),
	(0x02001800, 0x1200), (0x00000800, 0x1280), (0x15000020, 0x1800),
	(0x05000000, 0x1880), (0x00000020, 0x1a00), (0xffffffff, 0x2000),
	(0xffffffff, 0x4000),
]

outerFrontWord1Terms = [
	(0xf662b4bd, 0x0000000), (0xddb15cc4, 0x0000001), (0x224ea33b, 0x0000002),
	(0xffffffff, 0x0000004), (0x21823101, 0x0000008), (0x224ea33b, 0x0000010),
	(0xb1e73fd9, 0x0000020), (0x09441402, 0x0000040), (0x01001220, 0x0000048),
	(0xffffffff, 0x0000080), (0x667f336b, 0x0000100), (0xffffffff, 0x0000101),
	(0xffffffff, 0x0000110), (0x00008814, 0x0000200), (0x20002004, 0x0000208),
	(0x00000020, 0x0000248), (0xddb15cc4, 0x0000400), (0xffffffff, 0x0000402),
	(0xffffffff, 0x0000800), (0xc2304000, 0x0001000), (0x00120000, 0x0001008),
	(0x00200000, 0x0001040), (0x00000020, 0x0001048), (0x14000000, 0x0001200),
	(0x00000020, 0x0001248), (0x80006090, 0x0002000), (0xffffffff, 0x0004000),
	(0x00000001, 0x0008000), (0x00000800, 0x000a000), (0xffffffff, 0x0010000),
	(0x2246a33b, 0x0020000), (0x00000410, 0x0040000), (0x00000410, 0x0042000),
	(0x04010000, 0x0048000), (0x00000800, 0x004a000), (0xffffffff, 0x0080000),
	(0x15852c0f, 0x0100000), (0xfff7ff7f, 0x0120000), (0x08000014, 0x0200000),
	(0x00000012, 0x0202000), (0x00400000, 0x0208000), (0x00100000, 0x020a000),
	(0x00000010, 0x0240000), (0x00000010, 0x0242000), (0x04000000, 0x0248000),
	(0xddb15c44, 0x000400000), (0xfff7ff7f, 0x000500000), (0x80560608, 0x000800000),
	(0xffff3f7f, 0x001000000), (0x02080040, 0x002000000), (0x00460040, 0x002800000),
	(0xffff3f7f, 0x004000000), (0x00000025, 0x008000000), (0x00000020, 0x00a000000),
	(0x17000000, 0x010000000), (0x05000008, 0x010800000), (0x02001800, 0x012000000),
	(0x00000800, 0x012800000), (0x15000020, 0x018000000), (0x05000000, 0x018800000),
	(0x00000020, 0x01a000000), (0xffff3f7f, 0x020000000), (0xfff7ff7f, 0x040000000),
	(0xffffffff, 0x080000000), (0xbfffffff, 0x100000000), (0xffff3f7f, 0x200000000),
]

outerFrontWord2CoreTerms = [
	(0x1a83c5e4, 0x0000), (0xffffffff, 0x0001), (0xffffffff, 0x0004),
	(0x218a3101, 0x0008), (0x00008894, 0x0080), (0x20002004, 0x0088),
	(0xffffffff, 0x0100), (0xc2304000, 0x0200), (0x001a0000, 0x0208),
	(0x14000000, 0x0280), (0x224ea33b, 0x0400), (0x158d2c0f, 0x0800),
	(0xffffffff, 0x0c00), (0xddb15cc4, 0x1000), (0xffffffff, 0x1800),
	(0x09441402, 0x2000), (0x01001220, 0x2008), (0x00000020, 0x2088),
	(0x00200000, 0x2200), (0x00000020, 0x2208), (0x00000020, 0x2288),
	(0xffffffff, 0x4000),
]

outerFrontWord2ExtraTerms = [
	(0x05401555, 0x0002), (0x10c80002, 0x0010), (0x00400000, 0x0012),
	(0x8014c800, 0x0020), (0x05000004, 0x0022), (0x10000000, 0x0030),
	(0x40006008, 0x0040), (0x04002000, 0x0042), (0x10000008, 0x0050),
	(0x00024200, 0x0060), (0x04000200, 0x0062), (0x10020000, 0x0070),
]

outerFrontWord3Terms = [
	(0x0b400509, 0x000), (0xc2000000, 0x001), (0x0a429600, 0x002),
	(0x80000002, 0x004), (0x80010100, 0x005), (0x00008008, 0x008),
	(0x0004c000, 0x009), (0x00100000, 0x00c), (0x00100000, 0x00d),
	(0x00480080, 0x010), (0x0a400088, 0x012), (0x00200240, 0x020),
	(0x00001250, 0x022), (0x00000080, 0x030), (0x00000080, 0x032),
	(0x01020000, 0x040), (0x40020040, 0x041), (0x08000000, 0x044),
	(0x00802000, 0x048), (0x00001000, 0x049), (0x08000000, 0x04c),
	(0x11020100, 0x080), (0x01029000, 0x082), (0x01000000, 0x090),
	(0x01000000, 0x092), (0x00001000, 0x0a2), (0x80006090, 0x0100),
	(0x00000001, 0x0200), (0x00000800, 0x0300), (0x00000410, 0x0400),
	(0x00000410, 0x0500), (0x04010000, 0x0600), (0x00000800, 0x0700),
	(0x08000014, 0x0800), (0x00000012, 0x0900), (0x00400000, 0x0a00),
	(0x00100000, 0x0b00), (0x00000010, 0x0c00), (0x00000010, 0x0d00),
	(0x04000000, 0x0e00), (0xffffffff, 0x1000),
]

outerFrontWord4Terms = [
	(0x9a13abe8, 0x000), (0x224ea33b, 0x001), (0xffffffff, 0x002),
	(0xef7becfb, 0x004), (0xffffffff, 0x008), (0xddb15cc4, 0x010),
	(0xffffffff, 0x011), (0xffffffff, 0x020), (0x4a856940, 0x040),
	(0x35081104, 0x080), (0x00000100, 0x0c0), (0x80220080, 0x100),
	(0x08804800, 0x140), (0x10001000, 0x180), (0x0020001a, 0x200),
	(0x48800018, 0x240), (0x00000004, 0x280), (0x00200000, 0x300),
	(0x08800000, 0x340), (0xffffffff, 0x400),
]

outerPreRoundStep1Terms = [
	(0x77cdb19d, 0x0), (0xfdffb7bf, 0x1), (0xffffdf37, 0x2),
	(0xffffffff, 0x4), (0xdfd6ffff, 0x8), (0x80014531, 0x10),
	(0x01001039, 0x20), (0xa21a4200, 0x40), (0x10800800, 0x80),
	(0x49041000, 0x100), (0x0040a400, 0x200), (0x00840004, 0x400),
	(0x00140244, 0x800), (0x8040c000, 0x50), (0x00000018, 0xa0),
	(0x09000100, 0x110), (0x0b080000, 0x140), (0x00000002, 0x220),
	(0x00008800, 0x280), (0x00000030, 0x410), (0x00020200, 0x440),
	(0x00040000, 0x500), (0x00000045, 0x820), (0x08004000, 0x880),
	(0x00508040, 0xa00), (0x09000000, 0x150), (0x00000002, 0x2a0),
	(0x00008000, 0x450), (0x00000042, 0xa20), (0x0000c000, 0xa80),
	(0x00000002, 0xaa0),
]

outerPreRoundStep3Terms = [
	(0x8d3ecb10, 0x0), (0xffffffff, 0x1), (0x00010000, 0x2),
	(0x84200800, 0x4), (0x008687d4, 0x8), (0x00102020, 0x10),
	(0x80000000, 0x6), (0x00080000, 0xa), (0x04200100, 0xc),
	(0x00100000, 0x12), (0x09004000, 0x14), (0x00000010, 0x18),
	(0x08004000, 0x16), (0x01004000, 0x1c), (0x00004000, 0x1e),
]

outerPreRoundStep5Terms = [
	(0x2651b1ae, 0x0), (0xffffffff, 0x1), (0xffffffff, 0x2),
	(0x21001039, 0x4), (0xffffffff, 0x8), (0x10800800, 0x10),
	(0x0049a400, 0x20), (0xffffffff, 0x40), (0x00340244, 0x80),
	(0x00000018, 0x14), (0x00000002, 0x24), (0x00008800, 0x30),
	(0x20200045, 0x84), (0x08004000, 0x90), (0x00708040, 0xa0),
	(0x00000002, 0x34), (0x00200042, 0xa4), (0x0000c000, 0xb0),
	(0x00000002, 0xb4),
]

outerPreRoundStep13Terms = [
	(0x1fcfff3f, 0x0), (0x88600008, 0x1), (0xffffffff, 0x2),
	(0x00300080, 0x4), (0x28500048, 0x8), (0xa0000000, 0x10),
	(0x04600000, 0x5), (0xe87000c8, 0x9), (0x04500000, 0xc),
	(0x8c000008, 0x11), (0xe03000c0, 0x14), (0x2c000008, 0x18),
	(0x04700080, 0xd), (0x8c600008, 0x15), (0xac000008, 0x19),
	(0x2c500048, 0x1c), (0xec7000c8, 0x1d),
]

outerPreRoundStep16Terms = [
	(0x8b5c921c, 0x0), (0x9e1cf003, 0x1), (0xffffffff, 0x2),
	(0x11ab9cc9, 0x4), (0x41010c94, 0x8), (0x00114249, 0x10),
	(0x41010c84, 0x20), (0x200a0000, 0x40), (0x00000010, 0x80),
	(0x124400c2, 0x100), (0xc9228004, 0x200), (0x41010484, 0x400),
	(0xf1ddfbb7, 0x5), (0x236907a1, 0x9), (0x4517ecd6, 0xc),
	(0x01210480, 0x21), (0x45114cc4, 0x24), (0x00000200, 0x50),
	(0x22480321, 0x81), (0x0006a012, 0x84), (0x41010c94, 0xa0),
	(0x00000150, 0x110), (0x00000002, 0x140), (0x81000009, 0x210),
	(0x00820000, 0x240), (0x08000004, 0x300), (0x21690781, 0x401),
	(0x4517a4c6, 0x404), (0xaf6b07e1, 0xd), (0x8d2104c0, 0x25),
	(0x224a0321, 0x85), (0x236907a1, 0xa1), (0x4517ecd6, 0xa4),
	(0x00000110, 0x150), (0x00000010, 0x310), (0x00800000, 0x340),
	(0xad6b07c1, 0x405), (0xaf6b07e1, 0xa5), (0x00000010, 0x350),
]

outerPreRoundStep18Terms = [
	(0x6766e433, 0x0), (0xffffffff, 0x1), (0x44200408, 0x2),
	(0x2ad1a081, 0x4), (0x01084100, 0x8), (0x00061892, 0x10),
	(0x00202000, 0x6), (0x00400000, 0xc), (0x04060010, 0x12),
	(0x000000a0, 0x14), (0x00004002, 0x18), (0x00000020, 0x16),
]

outerPreRoundStep20Terms = [
	(0xdc5948eb, 0x0), (0x00088482, 0x1), (0x60088ec2, 0x2),
	(0xbff777ff, 0x4), (0xbfffffff, 0x8), (0x40000c80, 0x10),
	(0x0c3d457e, 0x20), (0xfb667fd7, 0x40), (0x00000240, 0x80),
	(0x0c314444, 0x100), (0xddb15cc4, 0x200), (0x20080000, 0x400),
	(0x000c013a, 0x800), (0x224ea33b, 0x1000), (0x000000c2, 0x2000),
	(0x40008000, 0x4000), (0x0c3d054e, 0x8000), (0x60088e42, 0x5),
	(0x20080680, 0x11), (0x40008cc2, 0x14), (0x9339b483, 0x21),
	(0xf3fbbeef, 0x22), (0x50ba980d, 0x24), (0x41010c84, 0x30),
	(0x00110249, 0xa0), (0x91311480, 0x101), (0xd1b11cc4, 0x102),
	(0x50b01804, 0x104), (0x41010c84, 0x110), (0x00110040, 0x180),
	(0x200a0000, 0x420), (0x00000200, 0x480), (0x0208a003, 0x801),
	(0x224aa22b, 0x802), (0x000a8009, 0x804), (0x00000209, 0x880),
	(0x0c3d457e, 0x900), (0x200a0000, 0xc00), (0xffffffff, 0x1200),
	(0x124000c2, 0x2020), (0x00000040, 0x2080), (0x100000c0, 0x2100),
	(0x00000002, 0x2400), (0x02400002, 0x2800), (0xc1228004, 0x4020),
	(0xc1200004, 0x4100), (0x00028000, 0x4800), (0x9139b483, 0x8001),
	(0xf17bb6cf, 0x8002), (0x503a900d, 0x8004), (0x41010484, 0x8010),
	(0x00110249, 0x8080), (0x200a0000, 0x8400), (0x104000c2, 0xa000),
	(0xc1228004, 0xc000), (0x200806c0, 0x15), (0x70f8be67, 0x25),
	(0x236906a1, 0x31), (0x4113acc6, 0x34), (0x50b01c44, 0x105),
	(0x01210480, 0x111), (0x41110cc4, 0x114), (0x00000200, 0x4a0),
	(0x2048a223, 0x805), (0x22480221, 0x811), (0x0002a002, 0x814),
	(0x9339b483, 0x901), (0xf3fbbeef, 0x902), (0x50ba980d, 0x904),
	(0x41010c84, 0x910), (0x00110249, 0x980), (0x00000200, 0xc80),
	(0x200a0000, 0xd00), (0x00000040, 0x20a0), (0x00000040, 0x2180),
	(0x00000002, 0x2420), (0x124000c2, 0x2900), (0x00000002, 0x2c00),
	(0x81000009, 0x40a0), (0x81000000, 0x4180), (0x00820000, 0x4420),
	(0x00800000, 0x4500), (0x00000009, 0x4880), (0xc1228004, 0x4900),
	(0x00020000, 0x4c00), (0x00000004, 0x6020), (0x00000004, 0x6100),
	(0x7078b647, 0x8005), (0x21690681, 0x8011), (0x4113a4c6, 0x8014),
	(0x00000200, 0x8480), (0x00000040, 0xa080), (0x00000002, 0xa400),
	(0x81000009, 0xc080), (0x00020000, 0xc400), (0x00000004, 0xe000),
	(0xa36b06e1, 0x35), (0x812104c0, 0x115), (0x224a0221, 0x815),
	(0x70f8be67, 0x905), (0x236906a1, 0x911), (0x4113acc6, 0x914),
	(0x00000200, 0xd80), (0x00000040, 0x2980), (0x00000002, 0x2d00),
	(0x81000009, 0x4980), (0x00820000, 0x4d00), (0x00800000, 0x6420),
	(0x00800000, 0x6500), (0x00000004, 0x6900), (0xa16b06c1, 0x8015),
	(0xa36b06e1, 0x915), (0x00800000, 0x6d00),
]

outerPreRoundStep21Terms = [
	(0xc40a3659, 0x0), (0xffffffff, 0x1), (0x11890200, 0x2),
	(0x0810428c, 0x4), (0x00000560, 0x8), (0xa2448440, 0x10),
	(0x00200a00, 0x6), (0x01000000, 0xa), (0x00104000, 0xc),
	(0x12c00000, 0x12), (0x00040000, 0x14), (0x00000442, 0x18),
	(0x00200000, 0xe), (0x00000800, 0x16), (0x00000002, 0x1a),
]

outerPreRoundStep22Terms = [
	(0x316108c2, 0x0), (0xffffffff, 0x1), (0xc8d01000, 0x2),
	(0x02082118, 0x4), (0x012208a1, 0x8), (0x04004400, 0x10),
	(0xc0102100, 0x6), (0x08001000, 0xa), (0x00048200, 0xc),
	(0x00000004, 0x12), (0x02084500, 0x14), (0x00004020, 0x18),
	(0x00048000, 0xe), (0x00000100, 0x16), (0x0000c200, 0x1c),
	(0x00008000, 0x1e),
]

outerPreRoundStep28Terms = [
	(0xcd579428, 0x0), (0xbffdfffe, 0x1), (0xfffffffd, 0x2),
	(0xf3ffffff, 0x4), (0xffffffff, 0x8), (0xb4757415, 0x10),
	(0x2ff4ffca, 0x20), (0xffffffff, 0x40), (0xddb15cc4, 0x80),
	(0x9db15cc4, 0x100), (0xffffffff, 0x200), (0x224ca33a, 0x400),
	(0xffffffff, 0x800), (0x224ea339, 0x1000), (0xfffffffd, 0x90),
	(0xbffdfffe, 0x500), (0xfffffffd, 0x1010),
]

outerPreRoundStep32Terms = [
	(0xbca990cb, 0x0), (0xffffffff, 0x1), (0x862021e0, 0x2),
	(0x10460240, 0x4), (0x60000c0a, 0x8), (0x20184004, 0x10),
	(0x00000050, 0x6), (0x40002400, 0xa), (0x00040000, 0xc),
	(0x00006000, 0x12), (0x00500004, 0x14), (0x21000000, 0x18),
	(0x00002000, 0x1a),
]

outerPreRoundStep35Terms = [
	(0x0150083f, 0x0), (0xffffffff, 0x1), (0x0008aa00, 0x2),
	(0x02020100, 0x4), (0x10201490, 0x8), (0xc481407a, 0x10),
	(0x20040000, 0x6), (0x10200000, 0xa), (0x02020180, 0xc),
	(0xc0000040, 0x12), (0xc2830040, 0x14), (0x08000010, 0x18),
	(0xc0000040, 0x16), (0x08000000, 0x1a), (0x02020000, 0x1c),
]

outerPreRoundStep36Terms = [
	(0x58f45057, 0x0), (0xffffffff, 0x1), (0x00010891, 0x2),
	(0x00280200, 0x4), (0x04400c00, 0x8), (0x18905348, 0x10),
	(0x00040802, 0xa), (0x00600000, 0xc), (0x08004050, 0x12),
	(0x40000204, 0x14), (0x00801000, 0x18), (0x40000000, 0x16),
	(0x00040000, 0x1a), (0x40000000, 0x1c), (0x40000000, 0x1e),
]

outerPreRoundStep38Terms = [
	(0x5fe0076e, 0x0), (0xffffffff, 0x1), (0x80110288, 0x2),
	(0x2906a041, 0x4), (0x10200010, 0x8), (0x00400300, 0x10),
	(0x8006a080, 0x6), (0x80010080, 0xa), (0x00080000, 0xc),
	(0x00005a00, 0x12), (0x20048000, 0x14), (0x80000080, 0xe),
	(0x00049800, 0x16), (0x00001000, 0x1a), (0x00001000, 0x1e),
]

outerTableLane0Terms = [
	(0x57e031c3, 0x00), (0x0e731103, 0x01), (0x10600100, 0x02), (0x10000000, 0x03),
	(0x1a220001, 0x04), (0x18000100, 0x05), (0x00002100, 0x06), (0x00002000, 0x07),
	(0x1a622001, 0x08), (0x18002100, 0x09), (0x10202101, 0x0a), (0x10002100, 0x0b),
	(0x00002100, 0x0c), (0x00002000, 0x0d), (0x40808020, 0x10), (0x00201140, 0x11),
	(0x00200040, 0x12), (0x00000180, 0x13), (0x01200180, 0x14), (0x01000080, 0x15),
	(0x00002180, 0x16), (0x00002000, 0x17), (0x01200040, 0x18), (0x01000000, 0x19),
	(0x01200000, 0x1a), (0x01000080, 0x1b), (0x00000080, 0x1c), (0x10200000, 0x20),
	(0x10000100, 0x21), (0x00002100, 0x22), (0x00002000, 0x23), (0x00002100, 0x28),
	(0x00002000, 0x29), (0x00200100, 0x30), (0x00002100, 0x32), (0x00002000, 0x33),
	(0x0a000000, 0x40), (0x08000000, 0x41), (0x08000000, 0x60), (0x08000000, 0x61),
	(0x00002000, 0x62), (0x00002000, 0x63), (0x00002000, 0x68), (0x00002000, 0x69),
	(0x00002000, 0x72), (0x00002000, 0x73), (0x00200000, 0x80), (0x00200000, 0x90),
	(0x00200000, 0xa0), (0x00200000, 0xb0),
]

outerTableLane1Terms = [
	(0xe42514dd, 0), (0x02810004, 1), (0x19000010, 2), (0x02080800, 3),
	(0x80520000, 4), (0x00100000, 5), (0x01000000, 6), (0xc4006130, 8),
	(0x00008222, 9), (0x01004010, 10), (0x00000200, 11), (0x80400000, 12),
	(0x00000200, 13), (0x01000000, 14), (0x00000200, 15),
]

outerTableLane5Terms = [
	(0x868aca50, 0), (0x854064c8, 1), (0x20300016, 2), (0x20002002, 3),
	(0x520d1200, 4), (0x00401100, 5), (0x00310000, 6),
]

outerTableLane6Terms = [
	(0x530a702f, 0), (0x00824441, 1), (0x08035830, 2), (0x08824190, 3),
	(0xa5544001, 4), (0x00204001, 5), (0x8c014000, 6), (0x08004100, 7),
]

outerTableLane9Terms = [
	(0x17a2bee8, 0), (0x383df723, 1), (0xc7c208dc, 2), (0x30cd3dc4, 4),
	(0xffffffff, 5), (0xffffffff, 6),
]

outerTableLane11Terms = [
	(0xd0bb2ebd, 0), (0x0000a502, 1), (0x00200005, 2), (0x00900000, 3),
	(0x010100b8, 4), (0x00082020, 5), (0x00000024, 6), (0x00000020, 7),
	(0x00004200, 8), (0xd0000800, 10), (0x80100000, 11), (0x00020010, 12),
	(0x40000000, 14),
]

outerTableLane12Terms = [
	(0x7c3ed75e, 0), (0x80001044, 1), (0x81830909, 2), (0x84020010, 3),
	(0x40400800, 4), (0x40001040, 5), (0x40020a00, 6), (0x40020010, 7),
	(0x201ccc82, 8), (0x20240402, 9), (0x00000802, 10), (0x04200002, 11),
	(0x18048800, 12), (0x10040000, 13), (0x00000800, 14),
]

outerTableLane13Terms = [
	(0xc19056fd, 0), (0x01542000, 1), (0x32b0086c, 2), (0x00120000, 3),
	(0x410001a2, 4), (0x05000100, 5), (0x20088020, 6), (0x04000000, 7),
]

outerTableLane14Terms = [
	(0x3cfd3b53, 0), (0x04008404, 1), (0x9a092020, 2), (0x20092000, 3),
	(0x42040852, 4), (0x00400002, 5), (0x02800002, 6), (0x00400002, 7),
	(0x02120180, 8), (0x00000200, 9), (0x02000001, 10), (0x02201810, 12),
	(0x00001000, 13), (0x02a00000, 14),
]

outerTableLane20Terms = [
	(0x09b1c801, 0), (0x54719560, 1), (0x3c38c757, 2), (0x00342202, 3),
	(0x5100c41d, 4), (0xffcbddfd, 6), (0xaa8a8a82, 8), (0x5004a602, 9),
	(0xafabcbdf, 10), (0x5475b762, 11), (0x5004a602, 12), (0x5475b762, 14),
]

outerHookOddTerms = [
	(0xde9fb102, 0x000), (0xffffffff, 0x001), (0xffffffff, 0x002), (0xffffffff, 0x004),
	(0x07ffffff, 0x008), (0x07ffffff, 0x010), (0x07ffffff, 0x020), (0x0402b030, 0x040),
	(0x00000001, 0x080), (0x00b80200, 0x100), (0x00280000, 0x140), (0x00a80001, 0x180),
	(0x00280000, 0x1c0), (0x00104006, 0x200), (0x00023002, 0x240), (0x00000005, 0x280),
	(0x001000c0, 0x300), (0x00000040, 0x340), (0x00000001, 0x380), (0xffffffff, 0x400),
	(0x07ffffff, 0x800),
]

currentOuterInitialTable = [
	0xb1e42d3b, 0x7d21e1cc, 0x70eaae14, 0xfa0235dc, 0x5c8dfca6, 0x5f192caa,
	0x6050f318, 0x98f98ae2, 0xf5ea5c8b, 0x3da11bc7, 0xf2d6955d, 0xdf5cfb53,
	0xc6f54dfa, 0xbbf0cef6, 0x1bb7a270, 0xc9395d2c, 0xe22ec582, 0xd28bbb8c,
	0x85a72e4d, 0x1c209916, 0x333fab30, 0x9a65bf14, 0x01303b6d, 0xcf7bb0ae,
	0x8363e40a, 0x7f487da6, 0x86986651, 0xc13ca4e6, 0xf1322977, 0x25bb95b9,
	0x0fc06396, 0x9eb24fcb, 0x3e270430, 0x26bf4893, 0x3b2e9fba, 0xa4e85491,
	0x6f2fa819, 0x979fd626, 0x3ad52274, 0x82b47c83, 0x91bb520e, 0x1fcf1f2e,
	0x03d19907, 0x2a0ecec1, 0x8f4f201a, 0x7b795bef, 0x7c976db3, 0x6411d213,
	0xdf965397, 0x0b6c56a7, 0xc80bbd70, 0x9adb84e8, 0xabacece0, 0xd89659c1,
	0xd2a4ee6f, 0x2be7d16d, 0x4d2e0bc0, 0x9c339c92, 0x7dca0da4, 0xd7204d4e,
	0x39f4c55b, 0x6305d02f, 0x700a6f8f, 0x29254d6f, 0xffca57cc, 0x1f99a500,
	0x23e3a447, 0x07dd84db, 0x5d8916c6, 0x5a6ddbc3, 0xe91d9124, 0x2e368e41,
	0xbc7c5645, 0xb07c7380, 0xf84acfe6, 0x2ed5b31e, 0x46ae7bdd, 0x3bd1b83f,
	0x28f41103, 0x0e710c01, 0xc846da3f, 0xb932e1b9, 0xafeb5e3b, 0xa33da0cf,
	0x74e76ce5, 0x2a9d963f, 0xf4f64805, 0xcdb232ea, 0x6f4bbfd0, 0xe3d595db,
	0xfc6bf981, 0x29fecd6d, 0xde0f5314, 0x3b3ccd26, 0x19111329, 0xb40b0978,
	0x5182fd39, 0x080d8471, 0x6dfa885e, 0x9ab721b5, 0x076a33cf, 0xd75a2b6c,
	0x1c1987d9, 0xb91d8220, 0x18453a20, 0x190d2ef3, 0xbd7ebdfa, 0x5c725362,
	0xef8196bb, 0x327dc87f, 0xa4a999bd, 0xf17082cf, 0x631f3b8e, 0x93f073e4,
	0x17dc28ff, 0x66310380, 0xe677d0d6, 0xa4558308, 0x099de2da, 0x03340d8e,
	0x430fc8a5, 0xa7ab71df, 0x31aad011, 0x82716a32, 0xa2841402, 0x56dcbdc7,
	0xfb14d097, 0x72ac63a5, 0x325c7adc, 0xd478e88f, 0x0151af21, 0x803e9710,
	0x17fd43d6, 0xdc12c6d4, 0xba03a905, 0xb33d7a23, 0x91856d97, 0xcdf4ef6f,
	0x513c0c06, 0x5ba2583c, 0x57695b1f, 0x566679e5, 0x2e51cc3e, 0x0c908a0f,
	0x797b6f8e, 0x19862663, 0x086e61d3, 0x61f98df3, 0xcfe134d7, 0x0ae4bc81,
	0x9bb18921, 0xa1cfa419, 0x27b0afab, 0x621fc926, 0xa6624f77, 0x230ea81f,
	0x317d7b93, 0xe294cfa5, 0x0a16a5bc, 0x4d9eb290, 0x9965aef9, 0xdf83a499,
	0x869495f8, 0x1bf724ed, 0xf5ce2c38, 0x0de34be9, 0x966970e2,
]

currentOuterInitialWords = [
	0x6dc9bf74, 0x31f0c2b6, 0x8310792a, 0xa2c14bc4, 0x3c55e264,
]

constructorSubstitution = [
	0xa4, 0x24, 0xf0, 0xde, 0x86, 0x8b, 0x16, 0xbb, 0x27, 0x32, 0x0b, 0xfa, 0x76, 0x4b, 0xdb, 0x43,
	0x6b, 0x41, 0x2a, 0x8d, 0x19, 0xb6, 0x97, 0x98, 0x13, 0xa5, 0xb3, 0x71, 0x09, 0x69, 0x83, 0x3c,
	0x77, 0x89, 0x08, 0xbe, 0x40, 0xbf, 0x5b, 0xda, 0xdd, 0x9e, 0x9b, 0x46, 0x51, 0x3d, 0xeb, 0x90,
	0x0d, 0x88, 0xab, 0xe6, 0xfd, 0xc3, 0x54, 0xae, 0x0f, 0x20, 0x60, 0x96, 0x95, 0xf9, 0x56, 0x8e,
	0xad, 0xb4, 0x6c, 0xed, 0x36, 0x4d, 0xc6, 0x68, 0xf1, 0x9f, 0x3a, 0x50, 0x58, 0xe3, 0x17, 0x1d,
	0x1c, 0xd9, 0x1e, 0x5a, 0x3e, 0x39, 0xe7, 0xb2, 0xc2, 0xe9, 0x48, 0xc7, 0x63, 0x21, 0x52, 0x2f,
	0xd3, 0xe0, 0x37, 0x38, 0xea, 0x14, 0xb0, 0xa1, 0x00, 0x5e, 0x8a, 0xd6, 0x57, 0x6e, 0x79, 0x87,
	0x78, 0x1f, 0x6f, 0xc4, 0x93, 0x30, 0x23, 0x2c, 0x2b, 0xc5, 0x22, 0xfc, 0x2d, 0x35, 0xe8, 0xa3,
	0x81, 0x8f, 0x45, 0x73, 0xe5, 0xf8, 0x44, 0x7f, 0xb7, 0x92, 0x0a, 0xe4, 0xc0, 0x74, 0xf2, 0x4c,
	0x9a, 0xce, 0xb5, 0x7b, 0x6a, 0xcd, 0x7c, 0x94, 0x75, 0xf4, 0xbd, 0xcb, 0x64, 0x66, 0x62, 0xbc,
	0xb9, 0x6d, 0x05, 0xc9, 0xdc, 0xef, 0xca, 0xf7, 0x72, 0xd1, 0x03, 0x5f, 0xcf, 0xfe, 0x18, 0xaf,
	0xd7, 0xdf, 0xe1, 0x82, 0xe2, 0xc1, 0x61, 0x34, 0xa8, 0x85, 0x2e, 0x9d, 0x53, 0x07, 0xfb, 0x33,
	0x55, 0xaa, 0x0e, 0x26, 0x5c, 0x25, 0x9c, 0xa7, 0x10, 0x80, 0x1a, 0xcc, 0xd5, 0x29, 0xc8, 0xa6,
	0xf6, 0x7d, 0x5d, 0xf5, 0x04, 0x47, 0x4e, 0x49, 0x70, 0xd8, 0xa2, 0xd2, 0xd4, 0x3b, 0x67, 0x28,
	0x0c, 0x31, 0x4a, 0x06, 0x3f, 0x99, 0x12, 0xec, 0xac, 0x11, 0xa0, 0xd0, 0x01, 0x4f, 0x91, 0x59,
	0xb8, 0x02, 0x7a, 0xa9, 0xb1, 0xba, 0x8c, 0x15, 0x1b, 0x7e, 0x65, 0xee, 0x84, 0xff, 0xf3, 0x42,
]


CONSTRUCTOR_AES_KEY = bytes([
    0x8c, 0x92, 0x0e, 0x14, 0x8b, 0x4f, 0x48, 0xa6,
    0x2f, 0x8a, 0x54, 0x97, 0x95, 0x23, 0x38, 0xcd,
])
CONSTRUCTOR_IV = bytes(range(16))
SEMANTIC_TAGS = [
    "sean", "vers", "grup", "head", "guid", "user", "sess", "key ",
    "valu", "type", "salt", "iviv", "sign", "tail", "itgr", "rand",
    "usag", "flur", "dong", "dval", "dtyp", "dsal", "dgui", "rbag",
    "time", "cfid", "poli", "leew", "dirs", "dstg", "filt", "base",
    "suff", "poli", "rtal", "rori", "rwri", "gval", "dval", "qhtz",
    "hi32", "drml", "mpos", "dmid",
]


def tag_initial_state(hardware: bytes) -> bytearray:
    state = bytearray(256)
    for i in range(256):
        q, r = divmod(i, 6)
        shift = (((q ^ ((q & 2) << 1)) + 5 * q * r) & 7)
        state[i] = rotl8(hardware[r], shift)
    return state


def tag_mix_step(state: bytearray, iteration: int) -> None:
    i = iteration & 0xFF
    case = state[i] & 3
    if case == 0:
        x = state[i]
        y = state[(5 * i + 8) & 0xFF]
        x2 = x * x
        y2 = y * y
        p = u32(y + 231 * x * y2 + x2 * y2 * y + 11 * x2 * x * y2 * y2 * y + 117 * x2 * x2 * x)
        r = go_mod_int32(go_int32(p), 599)
        state[i] = constructorSubstitution[(129 * r + 201) & 0xFF] ^ 0x1B
        return
    if case == 1:
        x = (state[i] << 8) | state[(i + 3) & 0xFF]
        y = (state[(i + 5) & 0xFF] << 8) | state[(i + 9) & 0xFF]
        x2 = x * x
        y2 = y * y
        n = u32(0x7E0D + 0xF707 * x * y2 * y2 * y + 0xA14B * x2 * x2 * x * y)
        state[i] = go_mod_int32(go_int32(n), 0xF6EB) & 0xFF
        return
    if case == 2:
        state[i] = (21 - 5 * (constructorSubstitution[state[i]] ^ 0x1B)) & 0xFF
        state[i] = ((state[i] ^ state[(i + 11) & 0xFF]) + 1) & 0xFF
    state[i] = rotl8(state[i], -state[(i + 1) & 0xFF])
    p = (state[i] << 24) | (state[(i + 17) & 0xFF] << 16) | (state[(2 * i) & 0xFF] << 8) | state[(i * i + 17) & 0xFF]
    x = u32(p + (((p << 3) & 0xFFFFFFFF) ^ (p >> 5)))
    y, z = x >> 8, x >> 16
    y2 = y * y
    z2 = z * z
    state[i] = u32(x * x * x + y2 * y2 * y + z2 * z2 * z2 * z + z) & 0xFF


def generate_tag_codebook(hardware: bytes) -> list[tuple[str, int]]:
    if len(hardware) != 6:
        raise SINFError("invalid hardware length")
    state = tag_initial_state(hardware)
    rounds = 2569 + 256 * (hardware[3] % 7)
    for i in range(rounds):
        tag_mix_step(state, i)
    state[:] = aes_cbc_encrypt(bytes(state), CONSTRUCTOR_AES_KEY, CONSTRUCTOR_IV)
    result: list[tuple[str, int]] = []
    seen: set[int] = set()
    for i in range(44):
        raw = u32(be32(bytes(state[4 * i:4 * i + 4])) * 0x75F58395 + 0x84BED201)
        if raw in seen:
            raise SINFError("ambiguous constructor codebook")
        seen.add(raw)
        result.append((SEMANTIC_TAGS[i], raw))
    return result


def _rotl32(x: int, n: int) -> int:
    n &= 31
    x &= 0xFFFFFFFF
    if n == 0:
        return x
    return ((x << n) | (x >> (32 - n))) & 0xFFFFFFFF


def _s32(x: int) -> int:
    x &= 0xFFFFFFFF
    return x - 0x100000000 if x >= 0x80000000 else x


def _outer_front_polynomial(inputs: list[int], terms: list[tuple[int, int]]) -> int:
    output = 0
    for mask, product in terms:
        value = mask
        p = product
        while p:
            bit = (p & -p).bit_length() - 1
            value &= inputs[bit]
            p &= p - 1
        output ^= value
    return u32(output)


def _outer_boolean_mask(inputs: list[int], terms: list[tuple[int, int]]) -> int:
    output = 0
    for mask, product in terms:
        value = mask
        for index in range(len(inputs)):
            if product & (1 << index):
                value &= inputs[index]
        output ^= value
    return u32(output)


OUTER_DIGEST_STOP = 0x6247750E
OUTER_DIGEST_HARDWARE_BIAS = 0xB03992B8
OUTER_DIGEST_CODEC_BIAS = 0x9FCE6288
OUTER_DIGEST_MAX_ITERATIONS = 1024
OUTER_DIGEST_COUNTER_BIAS = 0xF587D089


def _routes(*items):
    return list(items)


OUTER_DIGEST_HARDWARE_MAPS = [
    (_routes((18, 0x03FC0000)), _routes((3, 0x000007F8), (28, 0xF000000F)), [], _routes((28, 0xF000000F)), _routes((11, 0x0007F800))),
    (_routes((18, 0x03FC0000)), _routes((12, 0x000FF000)), [], [], _routes((1, 0x000001FE), (16, 0x00FF0000))),
    (_routes((27, 0xF8000007), (31, 0x8000007F)), _routes((7, 0x00003F80), (30, 0xC000003F)), _routes((7, 0x00007F80)), [], _routes((14, 0x003FC000))),
    (_routes((2, 0x000003FC), (15, 0x007F8000), (29, 0xE000001F)), _routes((9, 0x0001BE00)), _routes((9, 0x0001FE00)), [], _routes((30, 0xC000003F))),
    (_routes((28, 0xF000000F)), _routes((6, 0x00003DC0), (25, 0xFE000001)), _routes((25, 0xFE000001)), _routes((6, 0x00003FC0)), []),
    (_routes((19, 0x07F80000), (30, 0xC000003F)), _routes((8, 0x0000FD00)), [], _routes((8, 0x0000FF00)), _routes((2, 0x000003FC))),
]

OUTER_DIGEST_CODEC_MAPS = [
    (_routes((21, 0x1FE00000)), _routes((10, 0x0003FC00)), [], [], []),
    (_routes((9, 0x0001FE00)), [], [], [], _routes((24, 0xFF000000))),
    (_routes((11, 0x0007F800)), [], [], [], []),
    (_routes((4, 0x00000FF0), (16, 0x00FF0000)), _routes((26, 0xFC000003)), [], _routes((26, 0xFC000003)), _routes((19, 0x07F80000))),
    ([], [], [], [], []),
    (_routes((4, 0x00000FF0), (23, 0x7F800000)), _routes((14, 0x003FC000)), [], _routes((14, 0x003FC000)), _routes((6, 0x00003FC0))),
    (_routes((9, 0x0001FE00)), _routes((21, 0x1FE00000)), _routes((21, 0x1FE00000)), [], []),
    (_routes((31, 0x8000007F)), _routes((9, 0x0001FC00)), [], _routes((9, 0x0001FE00)), []),
    (_routes((2, 0x000003FC)), _routes((14, 0x00378000)), _routes((14, 0x003FC000)), [], []),
    ([], _routes((23, 0x7F800000)), [], [], []),
    (_routes((28, 0xF000000F)), _routes((8, 0x0000BF00)), _routes((8, 0x0000FF00)), [], []),
    (_routes((23, 0x7F800000)), _routes((18, 0x03FC0000)), [], [], []),
    ([], [], [], [], []),
]


def _outer_digest_route_byte(value: int, routes: list[tuple[int, int]]) -> int:
    output = 0
    for rotate, mask in routes:
        if mask != 0:
            output ^= _rotl32(value, rotate) & mask
    return output


def _apply_outer_digest_step(state: dict[str, int], hardware: bytes, codec: bytes, hardware_base: int, codec_phase: int) -> bool:
    exit_now = state["counter"] == OUTER_DIGEST_STOP
    core = state["x0"] ^ _rotl32(state["x4"], 20) ^ _rotl32(state["x10"], 22) ^ _rotl32(state["x28"], 17)
    next_x27 = u32(core ^ 0x4FF57B2B)
    residual = u32(0xE11C7FF6 ^ (state["x4"] & 0xFFF7BFFF) ^ (state["x10"] & 0xFFFFFDFF))
    next_x4, next_x10, next_x28 = state["x4"], state["x10"], state["x28"]
    for index, mapping in enumerate(OUTER_DIGEST_HARDWARE_MAPS):
        value = hardware[(hardware_base + index) % len(hardware)]
        next_x27 ^= _outer_digest_route_byte(value, mapping[0])
        residual ^= _outer_digest_route_byte(value, mapping[1])
        next_x4 ^= _outer_digest_route_byte(value, mapping[2])
        next_x10 ^= _outer_digest_route_byte(value, mapping[3])
        next_x28 ^= _outer_digest_route_byte(value, mapping[4])
    for index, mapping in enumerate(OUTER_DIGEST_CODEC_MAPS):
        value = codec[4 + (codec_phase + index) % len(OUTER_DIGEST_CODEC_MAPS)]
        next_x27 ^= _outer_digest_route_byte(value, mapping[0])
        residual ^= _outer_digest_route_byte(value, mapping[1])
        next_x4 ^= _outer_digest_route_byte(value, mapping[2])
        next_x10 ^= _outer_digest_route_byte(value, mapping[3])
        next_x28 ^= _outer_digest_route_byte(value, mapping[4])
    state["x0"] = u32(state["x27"] ^ (u32(next_x27) & 0xC7A9FFEF) ^ residual)
    state["x4"] = u32(next_x4)
    state["x10"] = u32(next_x10)
    state["x27"] = u32(next_x27)
    state["x28"] = u32(next_x28)
    state["counter"] = u32(state["counter"] - 1)
    return exit_now


def _apply_outer_digest_at_hardware_base(state: dict[str, int], hardware: bytes, codec: bytes, hardware_base: int) -> bool:
    if hardware_base >= 6:
        return False
    for _ in range(OUTER_DIGEST_MAX_ITERATIONS):
        codec_phase = u32(state["codec_selector"] + OUTER_DIGEST_CODEC_BIAS) % 13
        exit_now = _apply_outer_digest_step(state, hardware, codec, hardware_base, codec_phase)
        state["codec_selector"] = u32(state["codec_selector"] - 1)
        if exit_now:
            return True
    return False


def _outer_digest_initial_counter(control: int, seed: int) -> Optional[int]:
    if control not in (0x60319D83, 0x60319E4B, 0x60319D87):
        return None
    base = 0x62477516
    if control == 0x60319D87:
        base = u32(base + 4)
    return u32(base + u32(seed + OUTER_DIGEST_COUNTER_BIAS) % 7)


OUTER_TABLE_WORDS = 167
OUTER_TABLE_INITIAL_BASE = 5
OUTER_WRITER_SEED_BASE = 0x0A782F77
OUTER_WRITER_SEED_STATES = 167
OUTER_WRITER_SEED_STRIDE = 36


def _new_outer_state(hardware: bytes) -> dict[str, Any]:
    return {
        "words": list(currentOuterInitialWords),
        "hardware": list(hardware),
        "hardware_index": 0,
        "codec": bytearray(43),
        "source": bytearray(224),
        "tail": bytearray(140),
        "writer": bytearray(140),
        "selection_state": bytearray(32),
        "optional_word": 0x976DEC8D,
        "cycle_registers": [0, 0, 0, 0, 0],
    }


def _outer_table_indexes(base: int) -> Optional[list[int]]:
    if base >= OUTER_TABLE_WORDS:
        return None
    return [(base + offset) % OUTER_TABLE_WORDS for offset in outerTableLaneOffsets]


def _outer_next_table_base(base: int) -> Optional[int]:
    if base >= OUTER_TABLE_WORDS:
        return None
    return (24 * base + 58) % OUTER_TABLE_WORDS


def _outer_table_pending_s2(s2, tap70, tap112, tap154):
    return u32(s2 ^ (tap70 & 0x224EA33B) ^ (tap112 & 0x0E054C0F) ^ (tap70 & tap112) ^
               (tap154 & 0xDDB15CC4) ^ (tap112 & tap154) ^ 0x739060AE)


def _outer_table_lane0_pending_s1(pending_s2, s0, s1, s3, tap27, tap69, tap111, tap152):
    result = u32(0x569C3294 ^ (pending_s2 & 0xF7FEDFEF) ^ (s0 & 0x50E8C30C) ^ s1 ^
                 (s3 & 0xFFBFFCD7) ^ (s0 & s3 & 0x51E9E7AF) ^ (tap27 & 0x10612130) ^
                 (tap69 & 0x0A048000) ^ (tap27 & tap69 & 0x08402000) ^ (tap111 & 0x20A00002) ^
                 (tap27 & tap111 & 0x00200000) ^ (tap152 & 0xC0081008) ^ (tap27 & tap152 & 0x00001000))
    result ^= tap69 & tap152 & (~tap27) & (~tap111) & 0x00000004
    return u32(result)


def _outer_table_lane0_pending_s3(pending_s2, s0, s3, s4):
    return u32((pending_s2 & 0xEFFFEFEF) ^ (s0 & 0xF87FF72B) ^ s3 ^ (s4 & 0x0E09CD90) ^
               (s0 & s4 & 0x1FBDFDF7) ^ 0x2E6F04E6)


def _outer_table_lane5_pending_s4(s4, s0, pending_s1, s3):
    return u32(s4 ^ (s0 & 0x6DEDF7DD) ^ (pending_s1 & 0xF3FFEFFF) ^ (s3 & 0xDFDFEFFB) ^ 0xD6113160)


def _outer_table_lane18_mix(s0, s2, s1, s3):
    return u32(s0 ^ (s2 & 0xC4FF9CFA) ^ (s1 & 0x69FFF7FF) ^ (s3 & 0x11634268) ^
               (s2 & s3 & 0x3FFBF77F) ^ 0x3F98F797)


def _outer_table_lane19_late_mix(mix, tap2, tap44, tap86):
    return u32(mix ^ tap2 ^ tap44 ^ tap86 ^ 0xF0820E81)


def _outer_table_lane0_mask(pending_s2, s0, s1, s3, s4, tap27, tap69, tap111):
    return _outer_boolean_mask([pending_s2, s0, s1, s3, s4, tap27, tap69, tap111], outerTableLane0Terms)


def _outer_table_lane1_mask(pending_s1, pending_s2, pending_s3, s4):
    return _outer_boolean_mask([pending_s1, pending_s2, pending_s3, s4], outerTableLane1Terms)


def _outer_table_lane3_mask(s0, pending_s3):
    return u32(s0 ^ pending_s3 ^ 0x5D0BEBE6)


def _outer_table_lane4_mask(a, b, c, d):
    return u32(~(a ^ b ^ c ^ d))


def _outer_table_lane5_mask(pending_s1, s3, s0):
    return _outer_boolean_mask([pending_s1, s3, s0], outerTableLane5Terms)


def _outer_table_lane6_mask(s1, pending_s4, s0):
    return _outer_boolean_mask([s1, pending_s4, s0], outerTableLane6Terms)


def _outer_table_lane8_mask(a, b, c, d):
    return u32(~(a ^ b ^ c ^ d))


def _outer_table_lane9_mask(s2, s0, s4):
    return _outer_boolean_mask([s2, s0, s4], outerTableLane9Terms)


def _outer_table_lane10_mask(s2, s3, s4):
    return u32(s2 ^ s3 ^ s4 ^ 0x389CBD17)


def _outer_table_lane11_mask(s2, s0, s3, s1):
    return _outer_boolean_mask([s2, s0, s3, s1], outerTableLane11Terms)


def _outer_table_lane12_mask(s1, s0, s3, s4):
    return _outer_boolean_mask([s1, s0, s3, s4], outerTableLane12Terms)


def _outer_table_lane13_mask(s3, s2, s4):
    return _outer_boolean_mask([s3, s2, s4], outerTableLane13Terms)


def _outer_table_lane14_mask(s0, s2, s3, s4):
    return _outer_boolean_mask([s0, s2, s3, s4], outerTableLane14Terms)


def _outer_table_lane15_mask(a, b, c, d):
    return u32(~(a ^ b ^ c ^ d))


def _outer_table_lane16_mask(s1, s2, s3):
    return u32(s1 ^ s2 ^ s3 ^ 0xEB1C4C71)


def _outer_table_lane17_mask(s0, s1, s3):
    return u32(s0 ^ s1 ^ s3 ^ 0x5D1651A0)


def _outer_table_lane20_mask(pending_s0, s1, late_mix, s3):
    return _outer_boolean_mask([pending_s0, s1, late_mix, s3], outerTableLane20Terms)


def _outer_table_lane2_next_s0(pending_s2, pending_s1, pending_s3, s0):
    return u32(s0 ^ _rotl32(pending_s2, -1) ^ _rotl32(pending_s1, -9) ^ _rotl32(pending_s3, -18) ^ 0x5DE927CD)


def _outer_table_lane7_next_s0(s0, s1, s3, s4):
    return u32(s0 ^ (s1 & 0xFFFEFFFF) ^ (s3 & 0x7FFFF3FF) ^ (s4 & 0xFFFF6F7F) ^ 0xB9B2AAA4)


def _outer_table_lane8_next_s1(mix17, s2, mix16, s4):
    left = u32(((s2 & 0xFD9FFFFF) ^ 0xC404D3F6) | (mix16 ^ 0x48D4E698))
    right = u32(((mix16 & 0x7FFC7654) ^ 0x7B006204) | (s4 ^ 0x71AAE24B))
    return u32(mix17 ^ (~(left & right) & 0xFFFFFFFF))


def _outer_table_lane15_next_s4(s1, s4, s2, s0):
    mix_mask = 0x9C2CBF46
    from_s2 = u32((_rotl32(s2, -4) & mix_mask) ^ 0x9008B240)
    from_s0 = u32((_rotl32(s0, 21) & mix_mask) ^ 0x98283706)
    return u32(s4 ^ _rotl32(s1, -17) ^ 0x57417D47 ^ (from_s2 | from_s0))


def _outer_table_lane19_next_s0(mix):
    return u32(mix ^ 0xFE8EAE82)


def _outer_table_lane5_next_s2(s2, source0, source1, source2, codec0, codec1, codec2):
    return u32(s2 ^ ((codec0 >> 3) & 0x1F) ^ ((codec0 & 0x07) << 29) ^ ((source0 & 0xFF) << 6) ^
               ((codec2 & 0xFF) << 10) ^ ((source1 & 0xFF) << 14) ^ ((codec1 & 0xFF) << 19) ^
               ((source2 & 0xFF) << 22))


def _outer_table_lane2_mask(pending_s1, pending_s2, pending_s3, s0, s4):
    combined = u32(s0 ^ _rotl32(pending_s2, -1) ^ _rotl32(pending_s1, -9) ^ _rotl32(pending_s3, -18))
    parts = u32(((s4 & 0x0A213609) ^ 0x0A211601) |
                ((combined & 0x3D838485) ^ 0x0D830085) |
                ((pending_s2 & 0x1DC2642C) ^ 0x09006424) |
                ((s4 & 0x111D4A54) ^ 0x00000210))
    return u32(~parts & 0x7FFFFFFF)


def _outer_table_lane7_mask(s0, s1, s3, s4):
    return u32(s0 ^ (s1 & 0x00010000) ^ (s3 & 0x80000C00) ^ (s4 & 0xFFFF6F7F) ^ 0xCAC4EA7E)


def _outer_table_lane19_mask(mix, s1, s4, tap2, tap44, tap86):
    combined = u32(mix ^ tap2 ^ tap44 ^ tap86 ^ 0x0E0CA003)
    parts = u32(((s1 & 0x0813CD04) ^ 0x08030900) |
                ((s4 & 0x2B680826) ^ 0x2B600000) |
                ((combined & 0x486A2A10) ^ 0x402A2800) |
                ((combined & 0x39628612) ^ 0x28428610))
    return u32(((~parts) & 0x7FFFFFFF) | ((~s1) & 0x80000000))


def _outer_table_lane18_mask(s1, s3, s0, s2):
    return u32(s0 ^ (s1 & 0x69FFF7FF) ^ (s3 & 0xEE9CBD97) ^ (s2 & 0xC4FF9CFA) ^
               (s3 & s2 & 0x3FFBF77F) ^ 0x3182DFBF)


def _apply_outer_table_round_reduced(table: list[int], base: int, state: dict[str, Any]) -> Optional[int]:
    indexes = _outer_table_indexes(base)
    hardware = state["hardware"]
    if indexes is None or state["hardware_index"] >= len(hardware):
        return None
    s0, s1, s2, s3, s4 = state["words"]
    tap = lambda offset: table[(base + offset) % OUTER_TABLE_WORDS]
    pending_s2 = _outer_table_pending_s2(s2, tap(70), tap(112), tap(154))
    pending_s1 = _outer_table_lane0_pending_s1(pending_s2, s0, s1, s3, tap(27), tap(69), tap(111), tap(152))
    pending_s3 = _outer_table_lane0_pending_s3(pending_s2, s0, s3, s4)

    table[indexes[0]] ^= _outer_table_lane0_mask(pending_s2, s0, s1, s3, s4, tap(27), tap(69), tap(111))
    table[indexes[1]] ^= _outer_table_lane1_mask(pending_s1, pending_s2, pending_s3, s4)
    s2 = pending_s2
    table[indexes[2]] ^= _outer_table_lane2_mask(pending_s1, pending_s2, pending_s3, s0, s4)
    s0 = _outer_table_lane2_next_s0(pending_s2, pending_s1, pending_s3, s0)
    table[indexes[3]] ^= _outer_table_lane3_mask(s0, pending_s3)
    s3 = pending_s3
    table[indexes[4]] ^= _outer_table_lane4_mask(table[4], table[101], table[115], table[119])
    table[indexes[5]] ^= _outer_table_lane5_mask(pending_s1, s3, s0)
    s1 = pending_s1
    source = [hardware[(state["hardware_index"] + index) % len(hardware)] for index in range(3)]
    codec = state["codec"]
    s2 = _outer_table_lane5_next_s2(s2, source[0], source[1], source[2], codec[4], codec[6], codec[8])
    pending_s4 = _outer_table_lane5_pending_s4(s4, s0, pending_s1, s3)
    table[indexes[6]] ^= _outer_table_lane6_mask(s1, pending_s4, s0)
    s4 = pending_s4
    table[indexes[7]] ^= _outer_table_lane7_mask(s0, s1, s3, s4)
    s0 = _outer_table_lane7_next_s0(s0, s1, s3, s4)
    table[indexes[8]] ^= _outer_table_lane8_mask(table[28], table[72], table[76], table[123])
    s1 = _outer_table_lane8_next_s1(s1, s2, s3, s4)
    table[indexes[9]] ^= _outer_table_lane9_mask(s2, s0, s4)
    table[indexes[10]] ^= _outer_table_lane10_mask(s2, s3, s4)
    table[indexes[11]] ^= _outer_table_lane11_mask(s2, s0, s3, s1)
    table[indexes[12]] ^= _outer_table_lane12_mask(s1, s0, s3, s4)
    table[indexes[13]] ^= _outer_table_lane13_mask(s3, s2, s4)
    table[indexes[14]] ^= _outer_table_lane14_mask(s0, s2, s3, s4)
    table[indexes[15]] ^= _outer_table_lane15_mask(table[27], table[56], table[88], table[141])
    s4 = _outer_table_lane15_next_s4(s1, s4, s2, s0)
    table[indexes[16]] ^= _outer_table_lane16_mask(s1, s2, s3)
    table[indexes[17]] ^= _outer_table_lane17_mask(s0, s1, s3)
    table[indexes[18]] ^= _outer_table_lane18_mask(s1, s3, s0, s2)
    lane19_mix = _outer_table_lane18_mix(s0, s2, s1, s3)
    table[indexes[19]] ^= _outer_table_lane19_mask(lane19_mix, s1, s4, tap(2), tap(44), tap(86))
    s0 = _outer_table_lane19_next_s0(lane19_mix)
    late_mix = _outer_table_lane19_late_mix(lane19_mix, tap(2), tap(44), tap(86))
    pending_s0 = u32(late_mix ^ 0x71563C28)
    table[indexes[20]] ^= _outer_table_lane20_mask(pending_s0, s1, late_mix, s3)
    s0 = pending_s0

    state["words"] = [s0, s1, s2, s3, s4]
    state["hardware_index"] = (state["hardware_index"] + len(hardware) - 1) % len(hardware)
    return _outer_next_table_base(base)


def _outer_front_words(table: list[int], base: int, digest: dict[str, int]) -> tuple[list[int], int]:
    T = OUTER_TABLE_WORDS
    tb = lambda offset: table[(base + offset) % T]
    t14 = lambda offset: table[(14 * base + offset) % T]
    word0_inputs = [tb(106), tb(127), tb(148), tb(2), tb(23), tb(44), tb(64),
                    t14(134), t14(141), t14(51), t14(57), t14(9), t14(93), t14(99), digest["x0"]]
    word1_inputs = [tb(104), tb(125), tb(131), tb(132), tb(20), tb(41), tb(49), tb(6), tb(62), tb(7),
                    tb(83), tb(89), tb(90), t14(10), t14(13), t14(136), t14(138), t14(14), t14(52),
                    t14(55), t14(56), t14(94), t14(98), t14(134), t14(141), t14(51), t14(57), t14(9),
                    t14(93), t14(99), digest["x10"], digest["x27"], digest["x4"], digest["x0"]]
    word2_inputs = [tb(1), tb(105), tb(126), tb(132), tb(147), tb(21), tb(63), tb(7), tb(84), tb(90),
                    t14(14), t14(56), t14(98), tb(49), digest["x10"]]
    word3_inputs = [tb(107), tb(128), tb(149), tb(24), tb(3), tb(45), tb(66), tb(87),
                    t14(10), t14(136), t14(52), t14(94), digest["x4"]]
    word4_inputs = [tb(109), tb(130), tb(25), tb(46), tb(67), tb(88),
                    t14(12), t14(137), t14(53), t14(95), digest["x28"]]
    word2_core = _outer_front_polynomial(word2_inputs, outerFrontWord2CoreTerms)
    words = [
        _outer_front_polynomial(word0_inputs, outerFrontWord0Terms),
        _outer_front_polynomial(word1_inputs, outerFrontWord1Terms),
        u32(word2_core ^ _outer_front_polynomial(word2_inputs, outerFrontWord2ExtraTerms)),
        _outer_front_polynomial(word3_inputs, outerFrontWord3Terms),
        _outer_front_polynomial(word4_inputs, outerFrontWord4Terms),
    ]
    return words, word2_core


def _outer_front_source_prefix(table: list[int], base: int, words: list[int]) -> bytes:
    common = u32(words[1] ^ (words[4] >> 11) ^ 0x3B)
    out = bytearray(12)
    T = OUTER_TABLE_WORDS
    for index, (o0, o1, o2) in enumerate(outerFrontSourceExtras):
        out[index] = u32(common ^ table[(base + o0) % T] ^ (table[(base + o1) % T] >> 9) ^
                         (table[(base + o2) % T] >> 22)) & 0xFF
    return bytes(out)


def _outer_front_source_tail(table: list[int], base: int, old_word1: int, old_word4: int) -> bytes:
    pairs = ((36, 160, 118), (159, 116, 74), (115, 72, 30), (71, 28, 153))
    out = bytearray(4)
    T = OUTER_TABLE_WORDS
    for index, (o0, o1, o2) in enumerate(pairs):
        out[index] = (table[(7 * base + o0) % T] ^ old_word1 ^ (old_word4 >> 13) ^
                      (table[(7 * base + o1) % T] >> 17) ^ (table[(7 * base + o2) % T] >> 7) ^ 0xD3) & 0xFF
    return bytes(out)


def _outer_hook_polynomial(inputs: list[int], terms: list[tuple[int, int]]) -> int:
    output = 0
    for mask, product in terms:
        value = mask
        p = product
        while p:
            bit = (p & -p).bit_length() - 1
            value &= inputs[bit]
            p &= p - 1
        output ^= value
    return u32(output)


def _derive_outer_hook_seeds(table: list[int], base: int, digest: dict[str, int], word2_core: int) -> dict[str, int]:
    T = OUTER_TABLE_WORDS
    t14 = lambda offset: table[(14 * base + offset) % T]
    even = u32(digest["x28"] ^ (digest["x0"] >> 15))
    odd_inputs = [
        t14(55), t14(13), t14(138), _rotl32(t14(141), 27), _rotl32(t14(99), 27),
        _rotl32(t14(57), 27), _rotl32(t14(134), 27), _rotl32(t14(9), 27),
        _rotl32(t14(93), 27), _rotl32(t14(51), 27), digest["x27"], _rotl32(digest["x0"], 27),
    ]
    odd = _outer_hook_polynomial(odd_inputs, outerHookOddTerms)
    tail = u32(word2_core ^ (word2_core >> 21) ^ 0xEA794EE0)
    return {"even": even, "odd": odd, "tail": tail}


def _apply_outer_front(table: list[int], base: int, state: dict[str, Any], x1: int, counter_seed: int) -> Optional[dict[str, int]]:
    if base >= OUTER_TABLE_WORDS or state["hardware_index"] >= 6:
        return None
    counter = _outer_digest_initial_counter(x1, counter_seed)
    if counter is None:
        return None
    digest = {
        "x0": state["words"][0], "x4": state["words"][3], "x10": state["words"][2],
        "x27": state["words"][1], "x28": state["words"][4], "counter": counter,
        "codec_selector": 0x60319D93,
    }
    hardware_base = (state["hardware_index"] + 2) % 6
    digest_codec = bytes(state["codec"][:33])
    if not _apply_outer_digest_at_hardware_base(digest, bytes(state["hardware"]), digest_codec, hardware_base):
        return None
    old_word1, old_word4 = state["words"][1], state["words"][4]
    words, word2_core = _outer_front_words(table, base, digest)
    hooks = _derive_outer_hook_seeds(table, base, digest, word2_core)
    prefix = _outer_front_source_prefix(table, base, words)
    tail = _outer_front_source_tail(table, base, old_word1, old_word4)
    state["words"] = words
    state["source"][:12] = prefix
    state["source"][12:16] = tail
    return hooks


def _apply_outer_pre_round(table: list[int], base: int, state: dict[str, Any]) -> bool:
    hardware = state["hardware"]
    hw_index = state["hardware_index"]
    if base >= OUTER_TABLE_WORDS or hw_index >= len(hardware):
        return False
    T = OUTER_TABLE_WORDS
    codec = state["codec"]
    tap = lambda offset: table[(base + offset) % T]
    h = lambda offset: hardware[(hw_index + offset) % len(hardware)]
    c = lambda offset: codec[offset]
    w0, w1, w2, w3, w4 = state["words"]
    inputs1 = [w1, w2, w3, w4, tap(20), tap(22), tap(62), tap(63), tap(104), tap(105), tap(146), tap(147)]
    c1 = _outer_front_polynomial(inputs1, outerPreRoundStep1Terms)
    c2 = u32(0x16812FC0 ^ w2)
    inputs3 = [w0, tap(19), tap(61), tap(103), tap(144)]
    c3 = _outer_front_polynomial(inputs3, outerPreRoundStep3Terms)
    inputs5 = [w4, tap(18), tap(22), tap(60), tap(63), tap(105), tap(143), tap(147)]
    c5 = _outer_front_polynomial(inputs5, outerPreRoundStep5Terms)
    c6 = u32(0x80F13AFF ^ w1 ^ tap(17) ^ tap(100) ^ tap(142))
    c7 = u32(c2 ^ 0x525C4637 ^ _outer_pre_round_pivot_mix(tap(141), tap(57), tap(99), 0x28001AEF))
    c8 = u32(0x7D32827C ^ c1 ^ tap(14) ^ tap(56) ^ tap(98))
    c9 = u32(c3 ^ (h(2) << 7) ^ (c(14) << 8) ^ (h(3) << 14) ^ (c(12) << 16) ^
             _rotl32(h(4), -7) ^ (c(10) << 21))
    c10 = u32(c5 ^ (h(3) << 6) ^ (c(6) << 3) ^ (h(4) << 11) ^ (c(4) << 17) ^ (h(5) << 24) ^
              _rotl32(c(15), -2))
    c11 = u32(c6 ^ (h(4) << 1) ^ (c(11) << 9) ^ (h(5) << 9) ^ (c(9) << 19) ^
              _rotl32(h(0), -3) ^ _rotl32(c(7), -1))
    c12 = u32(c7 ^ (h(5) << 4) ^ (c(16) << 11) ^ (h(0) << 12) ^ (c(14) << 20) ^ (h(1) << 20) ^
              _rotl32(c(12), -6))
    inputs13 = [_rotl32(c10, -2), c8, _rotl32(c8, 2), _rotl32(c9, 3), _rotl32(c9, -15)]
    c13 = _outer_front_polynomial(inputs13, outerPreRoundStep13Terms)
    c14 = u32(0x8865AA8F ^ c10)
    inputs16 = [c10, c11, c12, c9, tap(12), tap(13), tap(53), tap(55), tap(95), tap(137), tap(138)]
    c16 = _outer_front_polynomial(inputs16, outerPreRoundStep16Terms)
    c17 = u32(c9 ^ 0xDD3114C4 ^ _outer_pre_round_pair_mix(tap(13), tap(55), tap(138), 0xFD7FB7CF))
    inputs18 = [c14, tap(10), tap(52), tap(94), tap(136)]
    c18 = _outer_front_polynomial(inputs18, outerPreRoundStep18Terms)
    inputs20 = [c10, c11, c12, c14, c17, c9, tap(9), tap(12), tap(13), tap(51), tap(53), tap(55),
                tap(93), tap(95), tap(137), tap(138)]
    c20 = _outer_front_polynomial(inputs20, outerPreRoundStep20Terms)
    inputs21 = [c13, tap(8), tap(50), tap(91), tap(133)]
    c21 = _outer_front_polynomial(inputs21, outerPreRoundStep21Terms)
    inputs22 = [c17, tap(7), tap(48), tap(90), tap(132)]
    c22 = _outer_front_polynomial(inputs22, outerPreRoundStep22Terms)
    c26 = u32(0xFBD326D7 ^ c21 ^ tap(2) ^ tap(85) ^ tap(127))
    inputs28 = [c18, c20, c21, c22, tap(3), tap(4), tap(42), tap(45), tap(46), tap(84), tap(88),
                tap(126), tap(128)]
    c28 = _outer_front_polynomial(inputs28, outerPreRoundStep28Terms)
    c30 = u32(c18 ^ 0xD8010444 ^
              _outer_pre_round_pair_mix(tap(46), tap(88), tap(4), 0x2FF6FFCB) ^
              _outer_pre_round_pair_mix(tap(165), tap(40), tap(123), 0xF7FFFB9F))
    c31 = u32(c20 ^ 0xA6499EC5 ^ tap(164) ^ tap(80) ^ tap(122) ^
              _outer_pre_round_pivot_mix(tap(45), tap(128), tap(3), 0xB4757417))
    inputs32 = [c26, tap(162), tap(37), tap(79), tap(121)]
    c32 = _outer_front_polynomial(inputs32, outerPreRoundStep32Terms)
    c33 = u32(c28 ^ 0x51B15C84 ^ _outer_pre_round_pair_mix(tap(36), tap(78), tap(161), 0x73B9DFAE))
    c34 = u32(c16 ^ 0x21440C1C ^
              _outer_pre_round_pivot_mix(tap(131), tap(47), tap(89), 0x20741D9D) ^
              _outer_pre_round_pair_mix(tap(41), tap(83), tap(166), 0xED4AF7E9) ^
              _outer_pre_round_pivot_mix(tap(35), tap(118), tap(160), 0x6C24FC61))
    inputs35 = [c30, tap(33), tap(75), tap(117), tap(159)]
    c35 = _outer_front_polynomial(inputs35, outerPreRoundStep35Terms)
    inputs36 = [c31, tap(32), tap(74), tap(116), tap(157)]
    c36 = _outer_front_polynomial(inputs36, outerPreRoundStep36Terms)
    c37 = u32(c32 ^ 0x7AE11E0B ^ _outer_pre_round_pivot_mix(tap(73), tap(156), tap(31), 0x45CE9FB5))
    inputs38 = [c33, tap(30), tap(71), tap(113), tap(155)]
    c38 = _outer_front_polynomial(inputs38, outerPreRoundStep38Terms)
    state["words"] = [c38, c35, c34, c37, c36]
    return True


OUTER_PRE_ROUND_TAP_MASK = 0x224EA33B


def _outer_pre_round_pivot_mix(a, b, pivot, mask):
    return u32((a & (~OUTER_PRE_ROUND_TAP_MASK & 0xFFFFFFFF)) ^ (b & OUTER_PRE_ROUND_TAP_MASK) ^
               (pivot & (a ^ b ^ mask)))


def _outer_pre_round_pair_mix(a, b, third, mask):
    return u32((((a ^ OUTER_PRE_ROUND_TAP_MASK) & (~(b ^ OUTER_PRE_ROUND_TAP_MASK) & 0xFFFFFFFF))) ^
               (third & mask))


def _outer_post_round_tap_mix(tap82, tap41, tap124, tap166):
    return u32(0x8901D237 ^
               (tap82 & 0x010A2108) ^ (tap41 & 0x40300201) ^ (tap82 & tap41 & 0x40200100) ^
               (tap124 & 0x03050000) ^ (tap82 & tap124 & 0x21400000) ^
               (tap41 & tap124 & 0x00240000) ^ (tap82 & tap41 & tap124 & 0x00600000) ^
               (tap166 & 0x14800490) ^ (tap82 & tap166 & 0x10020580) ^
               (tap41 & tap166 & 0x00000840) ^ (tap82 & tap41 & tap166 & 0x00000100) ^
               (tap124 & tap166 & 0x10800000) ^ (tap82 & tap124 & tap166 & 0x10400000) ^
               (tap82 & tap41 & tap124 & tap166 & 0x00400000))


def _outer_post_round_step(x14, x16, tap82, tap41, tap124, tap166):
    next_x16 = u32(x16 ^ _outer_post_round_tap_mix(tap82, tap41, tap124, tap166))
    next_x14 = u32(x14 ^ next_x16 ^ 0x0F015C57)
    return next_x14, next_x16


def _outer_post_round_with_seed(table: list[int], base: int, state: dict[str, Any], seed: Optional[int]) -> tuple[bool, Optional[int]]:
    if base >= OUTER_TABLE_WORDS:
        return False, seed
    T = OUTER_TABLE_WORDS
    x14, x16 = state["words"][2], state["words"][0]
    writer_seed = state["words"][4]
    writer_table_index = 0
    controls: list[int] = []
    if seed is not None:
        writer_table_index = u32(seed + 0xF587D089) % T
    indexes = [(base + 77) % T, (base + 36) % T, (base + 119) % T, (base + 161) % T]
    for _ in range(140):
        controls.append(x16)
        x14, x16 = _outer_post_round_step(x14, x16, table[indexes[0]], table[indexes[1]], table[indexes[2]], table[indexes[3]])
        if seed is not None:
            seed = _outer_writer_seed_step(seed)
        indexes = [(idx + 36) % T for idx in indexes]
    state["words"][0], state["words"][2] = x16, x14
    if seed is not None:
        output = _writer_transform(table, controls, writer_seed, writer_table_index)
        state["writer"] = bytearray(output)
        state["source"][92:232] = output
    return True, seed


def _writer_transform(table: list[int], controls: list[int], seed: int, table_index: int) -> bytes:
    T = OUTER_TABLE_WORDS
    if len(table) != T or len(controls) != 140 or table_index >= T:
        raise SINFError("writer transform input invalid")
    output = bytearray(140)
    for index, control in enumerate(controls):
        output[index] = ((control >> 11) ^ seed ^ (table[table_index] >> 19) ^
                         table[(table_index + 42) % T] ^ (table[(table_index + 82) % T] >> 17) ^ 0xD2) & 0xFF
        table_index = (table_index + 36) % T
    return bytes(output)


def _pair_transform(table: list[int], even_seed: int, odd_seed: int, even_index: int, odd_index: int) -> bytes:
    T = OUTER_TABLE_WORDS
    if len(table) != T or even_index >= T or odd_index >= T:
        raise SINFError("pair transform input invalid")
    output = bytearray(100)
    for index in range(50):
        a = even_index
        b = (a + 42) % T
        c = (a + 41) % T
        output[index * 2] = (even_seed ^ (table[a] >> 9) ^ table[b] ^ (table[c] >> 23) ^ 0x6D) & 0xFF
        even_index = c
        a = odd_index
        b = (a + 42) % T
        c = (a + 82) % T
        output[index * 2 + 1] = (odd_seed ^ (table[a] >> 19) ^ table[b] ^ (table[c] >> 13) ^ 0x87) & 0xFF
        odd_index = (2 * a + 41) % T
    return bytes(output)


def _tail_transform(table: list[int], seed: int, table_index: int) -> bytes:
    T = OUTER_TABLE_WORDS
    if len(table) != T or table_index >= T:
        raise SINFError("tail transform input invalid")
    output = bytearray(140)
    for index in range(140):
        a = table_index
        b = (a + 42) % T
        c = (a + 83) % T
        output[index] = (seed ^ (table[a] >> 18) ^ table[b] ^ (table[c] >> 2) ^ 0xB8) & 0xFF
        table_index = (table_index + T - 1) % T
    return bytes(output)


def _outer_writer_seed_step(seed: int) -> int:
    phase = u32(seed + 0xF587D953) % OUTER_WRITER_SEED_STATES
    return OUTER_WRITER_SEED_BASE + (phase + 124) % OUTER_WRITER_SEED_STATES


def _advance_outer_seed(seed: int, iterations: int) -> int:
    if iterations == 0:
        return seed
    phase = u32(_outer_writer_seed_step(seed) - OUTER_WRITER_SEED_BASE)
    phase = (phase + OUTER_WRITER_SEED_STRIDE * ((iterations - 1) % OUTER_WRITER_SEED_STATES)) % OUTER_WRITER_SEED_STATES
    return OUTER_WRITER_SEED_BASE + phase


def _outer_optional_first_index(seed: int) -> int:
    phase = u32(seed + 0xF587D4EE) % OUTER_WRITER_SEED_STATES
    return (phase + 114) % OUTER_WRITER_SEED_STATES


def _outer_optional_decode(word: int) -> int:
    positive = word & 0xDDB15CC4
    negative = u32(word) & (~0xDDB15CC4 & 0xFFFFFFFF)
    remainder = (-(positive - negative)) % 300
    centered = remainder - 300 if remainder >= 140 else remainder
    value = (centered + 4) & 0xFF
    low = ((value - 2 * (value & 0xF0)) ^ 0x02) & 0xFF
    high = 1 << 8 if 140 <= remainder < 184 else 0
    return 0x976DEC00 | high | low


def _outer_optional_active(value: int) -> bool:
    return (value & 0xFFFFFF00) == 0x976DEC00 and ((value & 0xFF) >= 0x80 or (value & 0xFF) == 0x0D)


def _optional_transform(value: int, selector: int) -> Optional[int]:
    if selector != 0x5D5C or (value & 0xFFFFFF00) != 0x976DEC00:
        return None
    low = value & 0xFF
    if low & 2 == 0:
        delta = 0x182
    elif low & 0x0C != 0:
        delta = 0x17A
    elif low & 0x70 == 0x70:
        delta = 0x09A
    else:
        delta = 0x19A
    return u32(0x976DEC00 + ((low + delta) & 0x1FF))


def _apply_outer_cycle_with_byte(state: dict[str, Any], current_byte: int) -> bool:
    if state["hardware_index"] >= 6:
        return False
    hardware = state["hardware"]
    hi = state["hardware_index"]
    h = lambda offset: hardware[(hi + offset) % len(hardware)]
    h0, h1, h2, h3, h4, h5 = h(0), h(1), h(2), h(4), h(5), h(5)
    h3, h4, h5 = h(3), h(4), h(5)
    current = current_byte & 0xFF
    codec = state["codec"]
    c4, c5, c7 = codec[4], codec[5], codec[7]
    c8, c9, c10 = codec[8], codec[9], codec[10]
    c12, c13 = codec[12], codec[13]
    c14, c15, c16 = codec[14], codec[15], codec[16]
    w = state["words"]
    w[0] = u32(w[0] ^ (h0 << 5) ^ (h1 << 8) ^ _rotl32(h2, 30) ^ (current << 3) ^ (current << 9) ^ (current << 20))
    w[1] = u32(w[1] ^ (h3 << 4) ^ (h4 << 14) ^ (h5 << 18) ^ (current << 3) ^ (current << 10) ^
                  _rotl32(current, 30) ^ _rotl32(c8, 26) ^ (c10 << 14) ^ (c12 << 10))
    w[2] = u32(w[2] ^ (h1 << 7) ^ (h2 << 2) ^ (h2 << 15) ^ (h3 << 12) ^ (h3 << 18) ^
                  _rotl32(h4, 28) ^ (current << 5) ^ (current << 6) ^ (current << 13) ^
                  (current << 16) ^ _rotl32(current, 28) ^ (c5 << 16) ^ (c7 << 5) ^
                  _rotl32(c10, 25) ^ (c12 << 17) ^ (c14 << 7) ^ (c16 << 23))
    w[3] = u32(w[3] ^ (h0 << 12) ^ (h1 << 22) ^ (h5 << 1) ^ (current << 2) ^ (current << 3) ^
                  (current << 15) ^ (current << 21) ^ (current << 23) ^ _rotl32(c5, 28) ^
                  (c7 << 19) ^ (c9 << 4))
    w[4] = u32(w[4] ^ _rotl32(h0, 26) ^ (h4 << 1) ^ (h5 << 11) ^ (current << 7) ^
                  (current << 11) ^ (current << 16) ^ (current << 18) ^ _rotl32(current, 28) ^
                  (c4 << 3) ^ _rotl32(c13, 28) ^ (c15 << 14))
    index = hi
    state["cycle_registers"] = [
        (index + 1) & 0xFFFFFFFFFFFFFFFF,
        (0xFFE67DDB + index) & 0xFFFFFFFFFFFFFFFF,
        h2,
        index >> 2,
        h5,
    ]
    return True


def _apply_outer_cycle(state: dict[str, Any], cycle_index: int) -> bool:
    if state["hardware_index"] >= 6 or cycle_index == 0 or cycle_index + 3 >= len(state["codec"]):
        return False
    return _apply_outer_cycle_with_byte(state, state["codec"][cycle_index + 3])


def _apply_outer_full_iteration(table: list[int], base: int, state: dict[str, Any], control: dict[str, int]) -> Optional[int]:
    initial_seed = control["counter_seed"]
    first_optional_index = _outer_optional_first_index(initial_seed)
    if first_optional_index >= OUTER_TABLE_WORDS:
        return None
    encoded_optional_index = u32(table[first_optional_index] ^ 0x224EA33B)
    second_optional_index = encoded_optional_index % OUTER_TABLE_WORDS
    optional_input = _outer_optional_decode(table[second_optional_index])
    state["optional_word"] = optional_input
    if _outer_optional_active(optional_input):
        transformed = _optional_transform(optional_input, 0x5D5C)
        if transformed is None:
            return None
        state["optional_word"] = transformed
    state["selection_state"] = bytearray([
        0x3B, 0x49, 0xF5, 0xF1, 0xB3, 0x5C, 0x4C, 0xE9,
        0xA1, 0xB9, 0x92, 0x63, 0x6A, 0xD5, 0xB9, 0x2C,
        0x2D, 0xF3, 0xFD, 0x98, 0x4B, 0xCD, 0x22, 0x37,
        0x4B, 0x63, 0x86, 0x18, 0x23, 0xD3, 0x34, 0x66,
    ])
    hooks = _apply_outer_front(table, base, state, control["x1"], control["counter_seed"])
    if hooks is None:
        return None
    even_seed = _advance_outer_seed(initial_seed, (144 * base + 5) % OUTER_TABLE_WORDS)
    odd_seed = _advance_outer_seed(initial_seed, (144 * base + 129) % OUTER_TABLE_WORDS)
    even_index = u32(even_seed + 0xF587D089) % OUTER_TABLE_WORDS
    odd_index = u32(odd_seed + 0xF587D089) % OUTER_TABLE_WORDS
    pair = _pair_transform(table, hooks["even"], hooks["odd"], even_index, odd_index)
    state["source"][32:132] = pair
    tail_seed = _advance_outer_seed(initial_seed, (139 * base) % OUTER_TABLE_WORDS)
    tail_index = u32(tail_seed + 0xF587D089) % OUTER_TABLE_WORDS
    state["tail"] = bytearray(_tail_transform(table, hooks["tail"], tail_index))
    if not _apply_outer_pre_round(table, base, state):
        return None
    next_base = _apply_outer_table_round_reduced(table, base, state)
    if next_base is None:
        return None
    control["counter_seed"] = _advance_outer_seed(control["counter_seed"], (139 * base + 29) % OUTER_TABLE_WORDS)
    ok, new_seed = _outer_post_round_with_seed(table, base, state, control["counter_seed"])
    if not ok:
        return None
    control["counter_seed"] = new_seed
    control["x1"] = 0x60319E4B
    return next_base


def _selection_source_from_outer_state(state: dict[str, Any], source_bytes: int) -> bytes:
    if source_bytes < SELECTION_SOURCE_PREFIX_BYTES + 16 or source_bytes > SELECTION_SOURCE_PREFIX_BYTES + 16 * MAXIMUM_MAPPED_SELECTION_MODULUS or (source_bytes - SELECTION_SOURCE_PREFIX_BYTES) % 16 != 0:
        raise SINFError(f"unsupported current selection source size {source_bytes}")
    full = bytearray(SELECTION_SOURCE_PREFIX_BYTES + 16 * MAXIMUM_MAPPED_SELECTION_MODULUS)
    full[:len(state["source"])] = state["source"]
    full[224:232] = state["writer"][132:140]
    full[232:232 + 128] = state["tail"][40:128]
    return bytes(full[:source_bytes])


def _native_outer_stop_step(words: list[int], accumulator: int) -> tuple[bool, int]:
    target = 0x05010000
    w11 = target ^ 0x050183F6
    w9 = words[3] ^ 0x189C788B ^ words[2]
    w10 = words[1]
    w9 |= w10 ^ 0xDC6E37EA
    w12 = words[4] ^ 0xC7C208DC
    w14 = words[2] ^ 0x00000C09
    w13 = words[2] ^ 0x399B2000
    w13 = u32((((w14 << 32) | w13)) >> 13)
    w14 = u32(w11 + 0xFA8E2A8C)
    w10 = (w14 ^ w10) & w12 & w13
    w9 |= w10
    w9 = u32(w9)
    w10 = u32(0x0FC20444 & ((w9 << 1) & 0xFFFFFFFF))
    w9 = u32(w9 - w10 + 0x87E10222)
    w10 = u32((accumulator ^ 0x5DB37CFE) & (w9 ^ 0x87E10222))
    w9 = u32((w9 & 0x4D191D94) ^ w10)
    accumulator = u32(w9 ^ 0x15AB616A)
    return w9 == target, accumulator


MAXIMUM_MAPPED_SELECTION_MODULUS = 18
SELECTION_SOURCE_ENVELOPE_BYTES = 224
SELECTION_SOURCE_PREFIX_BYTES = 32
SELECTION_SOURCE_BODY_BYTES = SELECTION_SOURCE_ENVELOPE_BYTES - SELECTION_SOURCE_PREFIX_BYTES
SELECTION_SIDB_BLOCK_BYTES = 16
SELECTION_SIDB_EXTENDED_TRAILER_BYTES = 16
MAXIMUM_SELECTION_SIDB_PAYLOAD_BYTES = 1 << 20
CURRENT_SIDB_CONTAINER_VERSION = 0x0007000B
MAXIMUM_DECODED_SIDB_REGISTRY_CANDIDATES = 128

SELECTION_STATE_AES_KEY = bytes([
    0x36, 0xC0, 0x11, 0x2F, 0xC8, 0x4C, 0x50, 0x17,
    0x62, 0x7F, 0x53, 0x53, 0x35, 0xE5, 0xE7, 0xC9,
])
SELECTION_STATE_IV = bytes([
    0x1C, 0x64, 0x35, 0xDF, 0x5C, 0xE3, 0x16, 0xCE,
    0x0F, 0x8F, 0xD0, 0xA4, 0x17, 0x9D, 0x12, 0x56,
])
SELECTION_STATE_INPUT_WHITENING = 0x1B
SELECTION_SIDB_AES_KEY = bytes([
    0xA3, 0x22, 0xEC, 0xAF, 0xA8, 0xC2, 0x68, 0xBF,
    0x49, 0x3C, 0x21, 0xC5, 0xD2, 0x57, 0x65, 0xFC,
])
SELECTION_SIDB_INPUT_WHITENING = bytes([
    0xE6, 0xF8, 0xCA, 0x44, 0x9D, 0x25, 0x58, 0xAD,
    0x57, 0x3C, 0x2D, 0x76, 0x5D, 0x9C, 0xA5, 0xCC,
])
SELECTION_SIDB_INPUT_MASK = bytes([
    0x0C, 0xC2, 0xA2, 0xEA, 0xE7, 0xB1, 0x7B, 0x94,
    0xB7, 0xD8, 0x82, 0x58, 0x10, 0x4B, 0xC5, 0xAD,
])
SELECTION_SIDB_OUTPUT_MASK = bytes([
    0xE4, 0x34, 0x93, 0x3C, 0x0B, 0x85, 0x61, 0x5E,
    0x68, 0x18, 0xFA, 0x61, 0x4F, 0x2F, 0x29, 0x9C,
])
SELECTION_SIDB_CHAIN_MASK = bytes([
    0x31, 0x7A, 0xA2, 0xC1, 0xA5, 0xBF, 0x38, 0xDB,
    0x5D, 0x73, 0x61, 0xBC, 0x2F, 0xB9, 0x7C, 0x7E,
])
CURRENT_CLASS_RECORD_MASK = bytes([
    0x49, 0x8B, 0x22, 0x11, 0x82, 0xB3, 0x19, 0x85,
    0x70, 0xDD, 0x90, 0x4F, 0xD9, 0x8C, 0x93, 0x17,
])


def be16(data: bytes) -> int:
    return (data[0] << 8) | data[1]


def _aes_encrypt_block(block: bytes, key: bytes) -> bytes:
    return aes_block_encrypt(block, key)


def _aes_decrypt_block(block: bytes, key: bytes) -> bytes:
    return aes_block_decrypt(block, key)


def _advance_selection_state(previous: bytearray, input_block: bytes) -> None:
    block = bytes(input_block[i] ^ SELECTION_STATE_INPUT_WHITENING ^ previous[i] for i in range(16))
    previous[:] = aes_block_encrypt(block, SELECTION_STATE_AES_KEY)


def _derive_selected_enrollment_key(source_tail: bytes, slot: int) -> bytes:
    if len(source_tail) == 0 or len(source_tail) % 16 != 0 or len(source_tail) // 16 > MAXIMUM_MAPPED_SELECTION_MODULUS:
        raise SINFError(f"invalid selection state source length {len(source_tail)}")
    blocks = len(source_tail) // 16
    if slot < 0 or slot >= blocks:
        raise SINFError(f"selection state slot {slot} is outside source block count {blocks}")
    previous = bytearray(SELECTION_STATE_IV)
    for index in range(slot + 1):
        _advance_selection_state(previous, source_tail[index * 16:(index + 1) * 16])
    return aes_block_encrypt(bytes(previous), SELECTION_SIDB_AES_KEY)


def _decode_selection_sidb_container_with_layout(data: bytes, layout: dict[str, int]) -> bytes:
    if (layout["payload_bytes"] <= 0 or layout["payload_bytes"] > MAXIMUM_SELECTION_SIDB_PAYLOAD_BYTES or
            layout["payload_bytes"] % 16 != 0 or layout["payload_offset"] < 4 or
            layout["payload_offset"] > len(data) - SELECTION_SIDB_EXTENDED_TRAILER_BYTES or
            layout["payload_bytes"] != len(data) - SELECTION_SIDB_EXTENDED_TRAILER_BYTES - layout["payload_offset"]):
        raise SINFError("selection SIDB has invalid body geometry")
    return bytes(data[layout["payload_offset"] + index] ^ SELECTION_SIDB_INPUT_MASK[index % 16]
                 for index in range(layout["payload_bytes"]))


def _decrypt_selection_sidb_payload_dynamic(data: bytes, key: bytes) -> bytes:
    if len(data) == 0 or len(data) > MAXIMUM_SELECTION_SIDB_PAYLOAD_BYTES or len(data) % 16 != 0:
        raise SINFError(f"selection SIDB body has invalid length {len(data)}")
    output = bytearray(len(data))
    for offset in range(0, len(data), 16):
        encoded_input = bytes(data[offset + i] ^ SELECTION_SIDB_INPUT_MASK[i] for i in range(16))
        decoded = aes_block_decrypt(encoded_input, key)
        for i in range(16):
            value = decoded[i] ^ SELECTION_SIDB_OUTPUT_MASK[i]
            if offset != 0:
                value ^= data[offset - 16 + i] ^ SELECTION_SIDB_CHAIN_MASK[i]
            output[offset + i] = value
    return bytes(output)


def _validate_sidb_container_authentication(container: bytes, source: bytes) -> None:
    if (len(source) < SELECTION_SOURCE_PREFIX_BYTES + 16 or
            len(source) > SELECTION_SOURCE_PREFIX_BYTES + 16 * MAXIMUM_MAPPED_SELECTION_MODULUS or
            (len(source) - SELECTION_SOURCE_PREFIX_BYTES) % 16 != 0 or len(container) < 16):
        raise SINFError("invalid SIDB authentication input geometry")
    key = bytes(source[i] ^ 0x1B for i in range(16))
    prefix = container[:-16]
    digest = hashlib.md5(prefix).digest()
    expected = aes_block_encrypt(digest, key)
    if not hmac.compare_digest(expected, container[-16:]):
        raise SINFError("SIDB container authentication failed")


def _native_sidb_root_cursor(hardware: bytes) -> int:
    if len(hardware) != 6:
        raise SINFError(f"invalid hardware identity length {len(hardware)}")
    factors = (0, 13, 15, 11, 19, 9)
    multiplier = 0x5F64AC89
    hash_value = 0
    polynomial = 0
    for i, value in enumerate(hardware):
        v = value
        hash_value = u32(hash_value ^ u32(v * multiplier + 0x1B4591CD))
        polynomial = u32(polynomial * factors[i] + v)
        multiplier = u32(multiplier + 0x34139)
    return 1 + ((hash_value ^ polynomial) % 12)


def _sidb_tree_word(data: bytes, offset: int, size: int, prefix_bits: int) -> int:
    buf = bytearray(4)
    for i in range(size):
        buf[4 - size + i] = data[offset + i] ^ CURRENT_CLASS_RECORD_MASK[(offset + i + 12) % len(CURRENT_CLASS_RECORD_MASK)]
    word = be32(bytes(buf))
    bits = size * 8
    width = word >> (bits - prefix_bits)
    if width == 0:
        width = bits
    if width == 32:
        return word
    return word & ((1 << width) - 1)


def _sidb_tree_raw_word(data: bytes, offset: int) -> int:
    return be32(bytes(data[offset + i] ^ CURRENT_CLASS_RECORD_MASK[(offset + i + 12) % len(CURRENT_CLASS_RECORD_MASK)] for i in range(4)))


DECODED_SIDB_NODE_HEADER_BYTES = 20
MAXIMUM_DECODED_SIDB_TREE_DEPTH = 32
MAXIMUM_DECODED_SIDB_TREE_NODES = 4096
DECODED_SIDB_RECORD_BYTES = 40
DECODED_SIDB_METADATA_BYTES = 20
DECODED_SIDB_PAYLOAD_BYTES = 16
DECODED_SIDB_TAIL_BYTES = 4


def _parse_decoded_sidb_tree(data: bytes, root_cursor: int) -> list[dict[str, int]]:
    if len(data) < DECODED_SIDB_NODE_HEADER_BYTES:
        raise SINFError("decoded SIDB tree has a truncated root")
    nodes: list[dict[str, int]] = []

    def parse(offset: int, limit: int, depth: int) -> int:
        if depth > MAXIMUM_DECODED_SIDB_TREE_DEPTH:
            raise SINFError("decoded SIDB tree exceeds maximum depth")
        if len(nodes) >= MAXIMUM_DECODED_SIDB_TREE_NODES:
            raise SINFError("decoded SIDB tree exceeds maximum node count")
        if offset < 0 or limit > len(data) or offset > limit or limit - offset < DECODED_SIDB_NODE_HEADER_BYTES:
            raise SINFError("decoded SIDB tree has a truncated node header")
        length = _sidb_tree_word(data, offset, 4, 5)
        if length < DECODED_SIDB_NODE_HEADER_BYTES or length > limit - offset:
            raise SINFError(f"decoded SIDB tree node has invalid length at offset {offset}")
        end = offset + length
        count = _sidb_tree_word(data, offset + 14, 2, 4)
        if count > MAXIMUM_DECODED_SIDB_TREE_NODES - len(nodes) - 1:
            raise SINFError("decoded SIDB tree has an excessive child count")
        nodes.append({"offset": offset, "length": length, "child_count": count})
        if count == 0:
            return end
        cursor = offset + DECODED_SIDB_NODE_HEADER_BYTES
        for _ in range(count):
            cursor = parse(cursor, end, depth + 1)
        if cursor != end:
            raise SINFError(f"decoded SIDB tree children do not fill node at offset {offset}")
        return end

    end = parse(root_cursor, len(data), 1)
    if len(data) - end > 15:
        raise SINFError("decoded SIDB tree has excessive trailing padding")
    return nodes


def _parse_decoded_sidb_registry(data: bytes, root_cursor: int) -> dict[str, Any]:
    nodes = _parse_decoded_sidb_tree(data, root_cursor)
    records: list[dict[str, Any]] = []
    for node in nodes:
        if node["child_count"] != 0 or node["length"] != DECODED_SIDB_NODE_HEADER_BYTES + DECODED_SIDB_PAYLOAD_BYTES:
            continue
        source_offset = node["offset"] + DECODED_SIDB_NODE_HEADER_BYTES
        mask_offset = (source_offset + 12) % len(CURRENT_CLASS_RECORD_MASK)
        metadata = data[node["offset"]:source_offset]
        payload = data[source_offset:source_offset + DECODED_SIDB_PAYLOAD_BYTES]
        tail = data[source_offset + DECODED_SIDB_PAYLOAD_BYTES:source_offset + DECODED_SIDB_PAYLOAD_BYTES + DECODED_SIDB_TAIL_BYTES]
        records.append({
            "metadata": metadata, "payload": payload, "tail": tail,
            "tail_available": 0, "source_offset": source_offset, "mask_offset": mask_offset,
        })
    return {"records": records, "tree": True}


def _parse_decoded_sidb_tagged_tree(data: bytes, root_cursor: int, decode) -> dict[str, Any]:
    geometry = _parse_decoded_sidb_tree(data, root_cursor)
    nodes: list[dict[str, Any]] = []
    by_cursor: dict[int, int] = {}
    children: list[list[int]] = [[] for _ in geometry]
    stack: list[int] = []
    for node in geometry:
        while stack and node["offset"] >= nodes[stack[-1]]["offset"] + nodes[stack[-1]]["length"]:
            stack.pop()
        parent = stack[-1] if stack else -1
        code = _sidb_tree_raw_word(data, node["offset"] + 4)
        tag = decode(code)
        if tag is None or len(tag) != 4:
            raise SINFError(f"decoded SIDB tree has unknown tag code at offset {node['offset']}")
        raw_id = _sidb_tree_raw_word(data, node["offset"] + 8)
        identifier = 0
        has_identifier = False
        if tag == "user":
            identifier = u32(raw_id * 0xA46FD0FF + 0xFE063531)
            has_identifier = True
        elif tag in ("key ", "vers", "type", "sign"):
            identifier = _sidb_tree_word(data, node["offset"] + 8, 4, 5)
            has_identifier = True
        index = len(nodes)
        entry = dict(node)
        entry.update({"tag": tag, "raw_id": raw_id, "identifier": identifier,
                      "has_identifier": has_identifier, "parent": parent})
        nodes.append(entry)
        by_cursor[node["offset"]] = index
        if parent >= 0:
            children[parent].append(index)
        stack.append(index)
    return {"nodes": nodes, "by_cursor": by_cursor, "children": children}


def _tagged_tree_children(tree: dict[str, Any], parent_cursor: int) -> list[int]:
    if not tree["nodes"]:
        raise SINFError("invalid decoded SIDB tree")
    parent = 0
    if parent_cursor != 0:
        if parent_cursor not in tree["by_cursor"]:
            raise SINFError(f"invalid SIDB parent cursor {parent_cursor}")
        parent = tree["by_cursor"][parent_cursor]
    return tree["children"][parent]


def _tagged_tree_find_child(tree, parent_cursor: int, tag: str, identifier: int) -> int:
    if len(tag) != 4:
        raise SINFError("invalid SIDB tag")
    for index in _tagged_tree_children(tree, parent_cursor):
        node = tree["nodes"][index]
        if node["tag"] == tag:
            if not node["has_identifier"]:
                raise SINFError(f"unsupported SIDB identifier tag {tag!r}")
            if node["identifier"] == identifier:
                return node["offset"]
    return 0


def _tagged_tree_find_child_by_tag(tree, parent_cursor: int, tag: str) -> int:
    if len(tag) != 4:
        raise SINFError("invalid SIDB tag")
    for index in _tagged_tree_children(tree, parent_cursor):
        if tree["nodes"][index]["tag"] == tag:
            return tree["nodes"][index]["offset"]
    return 0


def _tagged_tree_first_child(tree, parent_cursor: int) -> Optional[dict[str, Any]]:
    indexes = _tagged_tree_children(tree, parent_cursor)
    if not indexes:
        return None
    return tree["nodes"][indexes[0]]


def _read_sidb_schema_version(data: bytes, cursor: int, length: int) -> int:
    if cursor < 0 or cursor > len(data) or length < 36 or length > len(data) - cursor:
        raise SINFError("SIDB schema version leaf has invalid extent")
    version = 0
    for i in range(4):
        word = _sidb_tree_word(data, cursor + 20 + 4 * i, 4, 5)
        version = ((version << 8) | (word & 0xFF)) & 0xFFFFFFFF
    if version not in (0x10001, 0x10002):
        raise SINFError(f"unsupported SIDB schema version {version:#x}")
    return version


def _select_tagged_sidb_route(decode, sinf: bytes, body: bytes, root_cursor: int) -> dict[str, Any]:
    parsed = _parse_recovery_sinf(sinf)
    tree = _parse_decoded_sidb_tagged_tree(body, root_cursor, decode)
    if not tree["nodes"] or tree["nodes"][0]["tag"] != "sean":
        raise SINFError("unsupported SIDB root tag")

    def unsupported(parent: int, *tags: str) -> None:
        for index in tree["children"][parent]:
            for tag in tags:
                if tree["nodes"][index]["tag"] == tag:
                    raise SINFError(f"unsupported SIDB route tag {tag!r}")

    unsupported(0, "divi")

    def unique(parent: int, tag: str, identifier: Optional[int]) -> dict[str, Any]:
        match = None
        for index in tree["children"][parent]:
            node = tree["nodes"][index]
            if node["tag"] != tag or (identifier is not None and (not node["has_identifier"] or node["identifier"] != identifier)):
                continue
            if match is not None:
                raise SINFError(f"duplicate SIDB route tag {tag!r}")
            match = node
        if match is None:
            raise SINFError(f"missing SIDB route tag {tag!r}")
        return match

    version = unique(0, "vers", 1)
    if version["child_count"] != 0:
        raise SINFError("SIDB version is not a leaf")
    route: dict[str, Any] = {
        "version": _read_sidb_schema_version(body, version["offset"], version["length"]),
        "account_version": 0, "type_cursor": 0, "type_length": 0,
        "sign_cursor": 0, "sign_length": 0, "value_cursor": 0, "value_length": 0,
        "record_index": -1, "record": None, "window": b"",
    }
    group = unique(0, "grup", None)
    group_parent = tree["by_cursor"][group["offset"]]
    user_node = unique(group_parent, "user", parsed.user)
    user_parent = tree["by_cursor"][user_node["offset"]]
    account_version = unique(user_parent, "vers", 1)
    if account_version["child_count"] != 0:
        raise SINFError("SIDB account version is not a leaf")
    route["account_version"] = _read_sidb_schema_version(body, account_version["offset"], account_version["length"])
    if route["account_version"] != 0x10002:
        raise SINFError("unsupported SIDB account version")
    unsupported(user_parent, "gval")
    key_node = unique(user_parent, "key ", parsed.key)
    key_index = tree["by_cursor"][key_node["offset"]]
    type_node = unique(key_index, "type", 1)
    if type_node["child_count"] != 0 or type_node["length"] != 24:
        raise SINFError("unsupported SIDB type leaf geometry")
    route["type_cursor"], route["type_length"] = type_node["offset"], type_node["length"]
    sign_node = unique(key_index, "sign", 1)
    if sign_node["child_count"] != 0 or sign_node["length"] != 148:
        raise SINFError("unsupported SIDB sign leaf geometry")
    route["sign_cursor"], route["sign_length"] = sign_node["offset"], sign_node["length"]
    unsupported(key_index, "salt", "iviv", "dong")
    value_node = unique(key_index, "valu", None)
    first = _tagged_tree_first_child(tree, key_node["offset"])
    if first is None or first["offset"] != value_node["offset"]:
        raise SINFError("SIDB first key child is not valu")
    if value_node["child_count"] != 0 or value_node["length"] != DECODED_SIDB_NODE_HEADER_BYTES + DECODED_SIDB_PAYLOAD_BYTES:
        raise SINFError("invalid SIDB value leaf")
    route["value_cursor"], route["value_length"] = value_node["offset"], value_node["length"]
    start = value_node["offset"] + DECODED_SIDB_NODE_HEADER_BYTES
    if start > len(body) or len(body) - start < DECODED_SIDB_PAYLOAD_BYTES:
        raise SINFError("SIDB value window exceeds body")
    registry = _parse_decoded_sidb_registry(body, root_cursor)
    found = False
    for i, record in enumerate(registry["records"]):
        if record["source_offset"] == start:
            if found:
                raise SINFError("duplicate SIDB record offset")
            route["record_index"], route["record"], found = i, record, True
    if not found:
        raise SINFError("SIDB value is not a registry record")
    route["window"] = body[start:start + DECODED_SIDB_PAYLOAD_BYTES]
    return route


CLASS_WORKSPACE_MODULUS = 0x7FFF
CLASS_WORKSPACE_VALUE_COLUMN = bytes([0xFC, 0x24, 0x94, 0x78, 0xCA, 0xE1, 0x7A, 0x5B])
CLASS_WORKSPACE_VALUE_OFFSET = bytes([0xC2, 0x87, 0xA5, 0xFB, 0x4C, 0x3E, 0xEA, 0x35])

ACCOUNT_CLASS_DIGEST_PREFIX = bytes([
    0x5B, 0x53, 0xBA, 0xE2, 0xA6, 0x6F, 0x01, 0x67, 0x73, 0x29, 0x10, 0xC5, 0x20, 0x99, 0xB7, 0x33, 0x81,
])
ACCOUNT_CLASS_DIGEST_SUFFIX = bytes([
    0x54, 0xDA, 0x7B, 0x97, 0xE1, 0xF9, 0x0E, 0xC3, 0xAE, 0x64, 0x6E, 0x3A,
])
ACCOUNT_CLASS_AES_KEY = bytes([
    0x75, 0x8F, 0xA5, 0x2A, 0xE1, 0xB0, 0x73, 0x0B, 0x84, 0x47, 0x87, 0x57, 0xF0, 0x23, 0xCD, 0x38,
])


def _class_workspace_galois_multiply(left: int, right: int) -> int:
    result = 0
    left &= 0xFF
    right &= 0xFF
    for _ in range(8):
        if right & 1:
            result ^= left
        high = left & 0x80
        left = (left << 1) & 0xFF
        if high:
            left ^= 0x1B
        right >>= 1
    return result & 0xFF


def _class_workspace_modular_power(base: int, exponent: int) -> int:
    value = base % CLASS_WORKSPACE_MODULUS
    result = 1
    exponent = int(exponent)
    while exponent:
        if exponent & 1:
            result = result * value % CLASS_WORKSPACE_MODULUS
        value = value * value % CLASS_WORKSPACE_MODULUS
        exponent >>= 1
    return result


def _class_workspace_polynomial_word(limbs: list[int]) -> int:
    diagonal0 = limbs[0] + limbs[8]
    diagonal1 = limbs[1] + limbs[3]
    diagonal2 = limbs[2] + limbs[4] + limbs[6]
    diagonal3 = limbs[5] + limbs[7]
    return u32(diagonal0 + (diagonal1 << 8) + (diagonal2 << 16) + (diagonal3 << 24))


def _class_workspace_power_factor(components: tuple[int, int, int]) -> int:
    norm = 0
    for component in components:
        norm += component * component
    norm %= CLASS_WORKSPACE_MODULUS
    square = norm * norm % CLASS_WORKSPACE_MODULUS
    fourth = square * square % CLASS_WORKSPACE_MODULUS
    eighth = fourth * fourth % CLASS_WORKSPACE_MODULUS
    sixteenth = eighth * eighth % CLASS_WORKSPACE_MODULUS
    thirty_second = sixteenth * sixteenth % CLASS_WORKSPACE_MODULUS
    return (((thirty_second * eighth % CLASS_WORKSPACE_MODULUS) * fourth % CLASS_WORKSPACE_MODULUS) * norm) % CLASS_WORKSPACE_MODULUS


def _class_workspace_initialize(word: int) -> dict[str, Any]:
    exponent = word % CLASS_WORKSPACE_MODULUS + 1
    seed = word % CLASS_WORKSPACE_MODULUS
    product = [0] * 9
    current = [seed] * 9
    for i in range(9):
        base = (exponent + i) % CLASS_WORKSPACE_MODULUS
        product[i] = _class_workspace_modular_power(base, exponent)
    return {"product": product, "current": current, "seed": seed}


def _class_workspace_schedule_cell(state: dict[str, Any], row: int, column: int) -> None:
    if row < 0 or row >= 3 or column < 0 or column >= 3 or state["seed"] >= CLASS_WORKSPACE_MODULUS:
        raise SINFError("invalid class workspace cell or seed")
    product = state["product"]
    current = state["current"]
    for i in range(9):
        if product[i] >= CLASS_WORKSPACE_MODULUS or current[i] >= CLASS_WORKSPACE_MODULUS:
            raise SINFError("invalid class workspace residue")
    position = row * 3 + column
    force = 0
    for other in range(3):
        if other == row:
            continue
        difference = [0, 0, 0]
        for coordinate in range(3):
            left = product[row * 3 + coordinate]
            right = product[other * 3 + coordinate]
            difference[coordinate] = (left + CLASS_WORKSPACE_MODULUS - right) % CLASS_WORKSPACE_MODULUS
        weight = _class_workspace_power_factor(tuple(difference))
        delta = u32(product[other * 3 + column] - product[position])
        force = u32(force + delta * weight)
    exponent = product[position] + state["seed"] + current[position]
    power = _class_workspace_modular_power(5, exponent % 150)
    forward = (force + power + state["seed"]) % CLASS_WORKSPACE_MODULUS
    updated = (forward + current[position]) % CLASS_WORKSPACE_MODULUS
    current[position] = updated
    product[position] = (product[position] + updated) % CLASS_WORKSPACE_MODULUS


def _class_workspace_schedule_pass(state: dict[str, Any]) -> None:
    for column in range(3):
        for row in range(3):
            _class_workspace_schedule_cell(state, row, column)


def _class_workspace_class_value(limbs: list[int]) -> bytes:
    word = _class_workspace_polynomial_word(limbs)
    result = bytearray(CLASS_WORKSPACE_VALUE_OFFSET)
    for input_index in range(4):
        value = (word >> (8 * input_index)) & 0xFF
        for output_index in range(8):
            column_index = (output_index - input_index + 8) % 8
            result[output_index] ^= _class_workspace_galois_multiply(CLASS_WORKSPACE_VALUE_COLUMN[column_index], value)
    return bytes(result)


def _account_class_digest(hardware: bytes, user: int, key_id: int) -> bytes:
    if len(hardware) != 6:
        raise SINFError(f"account class hardware has {len(hardware)} bytes, want 6")
    message = bytearray(45)
    message[0:17] = ACCOUNT_CLASS_DIGEST_PREFIX
    message[17:23] = hardware
    message[23:27] = struct.pack(">I", u32(key_id))
    message[27:31] = struct.pack(">I", u32(user))
    message[31] = 0xFF
    message[32] = 0xFF
    message[33:45] = ACCOUNT_CLASS_DIGEST_SUFFIX
    return hashlib.sha1(bytes(message)).digest()


def _account_class_first_operand(digest: bytes) -> bytes:
    return aes_block_encrypt(digest[:16], ACCOUNT_CLASS_AES_KEY)[:8]


def _account_class_key_from_digest(digest: bytes) -> bytes:
    first = _account_class_first_operand(digest)
    second = bytearray(8)
    for order in range(2):
        word = be16(digest[16 + 2 * order:18 + 2 * order])
        state = _class_workspace_initialize(word)
        _class_workspace_schedule_pass(state)
        value = _class_workspace_polynomial_word(state["product"])
        second[4 * order:4 * order + 4] = struct.pack(">I", value)
    key = bytearray(16)
    for i in range(8):
        value = 0
        for j in range(8):
            value ^= _class_workspace_galois_multiply(first[(i + j) % 8], second[j])
        key[i] = value
        key[i + 8] = value
    return bytes(key)


def _account_class_key(hardware: bytes, user: int, key_id: int) -> bytes:
    return _account_class_key_from_digest(_account_class_digest(hardware, user, key_id))


def _parse_recovery_sinf(blob: bytes) -> SINFSelector:
    fields = parse_sinf_fields(blob)
    selector = sinf_selector(blob, fields)
    count = 0
    for atom in fields:
        if atom.typ == "priv":
            count += 1
    if count != 1:
        raise SINFError(f'SINF requires one "priv" atom, found {count}')
    return selector


def _enrollment_sinf_selector(blob: bytes) -> tuple[int, int]:
    selector = _parse_recovery_sinf(blob)
    return selector.user, selector.key


def _current_sinf_logical_source(sinf: bytes) -> tuple[bytes, int, int]:
    fields = parse_sinf_fields(sinf)
    source = sinf_private_payload(sinf, fields)
    if len(source) < 48:
        raise SINFError("SINF private source is too short")
    body_bytes = len(source) - 16
    trailer_bytes = body_bytes % 16
    ciphertext_bytes = body_bytes - trailer_bytes
    if ciphertext_bytes < 32 or trailer_bytes not in (0, 8):
        raise SINFError("SINF private block geometry is invalid")
    encoded_bytes = 16 + ciphertext_bytes
    if any(source[encoded_bytes:]):
        raise SINFError("SINF private trailer is not zero")
    return source[:encoded_bytes], ciphertext_bytes, trailer_bytes


def _validate_current_sinf_precursor(sinf: bytes, precursor: bytes) -> bool:
    logical, ciphertext_bytes, trailer_bytes = _current_sinf_logical_source(sinf)
    key = bytes(value ^ 0x1B for value in precursor)
    decrypted = aes_cbc_decrypt(logical[16:16 + ciphertext_bytes], key, logical[:16])
    plaintext = decrypted + bytes(trailer_bytes)
    expected = (("key ", 24), ("iviv", 24), ("tmpr", 24), ("righ", 0), ("name", 264))
    cursor = 0
    for typ, size in expected:
        if len(plaintext) - cursor < 8:
            return False
        atom_size = be32(plaintext[cursor:cursor + 4])
        if atom_size < 8 or atom_size > len(plaintext) - cursor or plaintext[cursor + 4:cursor + 8] != typ.encode("latin1"):
            return False
        if typ == "righ":
            rights = plaintext[cursor + 8:cursor + atom_size]
            if len(rights) < 80 or len(rights) > 256 or len(rights) % 8 != 0:
                return False
        elif atom_size != size:
            return False
        cursor += atom_size
    return cursor == len(plaintext)


def _current_sinf_model_probe(sinf: bytes) -> tuple[bytes, bytes]:
    logical, _, _ = _current_sinf_logical_source(sinf)
    return logical[:16], logical[16:32]


def _model_key_probe_accepts(probe: tuple[bytes, bytes], model_key: bytes) -> bool:
    iv, ciphertext = probe
    first = bytearray(aes_block_decrypt(ciphertext, model_key))
    for index in range(16):
        first[index] ^= iv[index]
    return bytes(first[:8]) == b"\x00\x00\x00\x18key "


def _authenticate_class_valu(probe, sinf: bytes, class_key: bytes, valu: bytes) -> tuple[Optional[bytes], bool]:
    model_key = aes_block_decrypt(valu, class_key)
    if not _model_key_probe_accepts(probe, model_key):
        return None, False
    precursor = bytes(value ^ 0x1B for value in model_key)
    if not _validate_current_sinf_precursor(sinf, precursor):
        return None, False
    return precursor, True


def _derive_class_valu_from_masked_words(masked: bytes) -> bytes:
    output = bytearray(16)
    for word in range(4):
        offset = word * 4
        x = be32(masked[offset:offset + 4])
        output[offset:offset + 4] = struct.pack(">I", u32(x * 0xA46FD0FF + 0xFE063531))
    return bytes(output)


def _derive_class_valu_window(record: dict[str, Any], window_offset: int) -> bytes:
    if window_offset < 0 or window_offset > record["tail_available"] or record["tail_available"] > 4:
        raise SINFError(f"class record window offset is invalid: {window_offset}")
    material = record["payload"] + record["tail"]
    masked = bytearray(16)
    for index in range(16):
        position = window_offset + index
        mask_position = position + record["mask_offset"]
        masked[index] = material[position] ^ CURRENT_CLASS_RECORD_MASK[mask_position % len(CURRENT_CLASS_RECORD_MASK)]
    return _derive_class_valu_from_masked_words(bytes(masked))


def _derive_current_sinf_precursor_from_class(class_key: bytes, valu: bytes) -> bytes:
    plaintext = aes_block_decrypt(valu, class_key)
    return bytes(value ^ 0x1B for value in plaintext)


def _authenticate_selected_class_value(sinf: bytes, registries: list[dict[str, Any]], record_index: int, class_key: bytes) -> dict[str, Any]:
    if len(registries) != 1:
        raise SINFError("selected class requires one registry")
    registry = registries[0]
    records = registry["registry"]["records"]
    if record_index < 0 or record_index >= len(records):
        raise SINFError(f"selected class record index is invalid: {record_index}")
    record = records[record_index]
    if record["mask_offset"] < 0 or record["mask_offset"] >= len(CURRENT_CLASS_RECORD_MASK):
        raise SINFError(f"selected class record mask offset is invalid: {record['mask_offset']}")
    valu = _derive_class_valu_window(record, 0)
    probe = _current_sinf_model_probe(sinf)
    precursor, accepted = _authenticate_class_valu(probe, sinf, class_key, valu)
    if not accepted or precursor is None:
        raise SINFError("authenticated SINF accepted no class precursor")
    return {
        "record_index": record_index, "record": record, "precursor": precursor,
        "class_key_digest": hashlib.sha256(class_key).digest(), "route_evidence": {},
    }


def _authenticate_tagged_selection(decode, sinf: bytes, registries: list[dict[str, Any]], hardware: bytes, root_cursor: int, user: int, key_id: int) -> dict[str, Any]:
    if len(registries) != 1 or not registries[0]["registry"]["tree"] or len(registries[0]["data"]) == 0:
        raise SINFError("tagged SIDB selection requires one decoded tree")
    parsed_user, parsed_key = _enrollment_sinf_selector(sinf)
    if parsed_user != user or parsed_key != key_id:
        raise SINFError("SINF selector does not match requested selector")
    route = _select_tagged_sidb_route(decode, sinf, registries[0]["data"], root_cursor)
    records = registries[0]["registry"]["records"]
    record_index = route["record_index"]
    if record_index < 0 or record_index >= len(records) or records[record_index] != route["record"]:
        raise SINFError("selected SIDB record disagrees with registry")
    key = _account_class_key(hardware, user, key_id)
    selected = _authenticate_selected_class_value(sinf, registries, record_index, key)
    selected["route_evidence"] = {
        "root_version": route["version"], "account_version": route["account_version"],
        "type_cursor": route["type_cursor"], "type_length": route["type_length"],
        "sign_cursor": route["sign_cursor"], "sign_length": route["sign_length"],
        "value_cursor": route["value_cursor"], "value_length": route["value_length"],
        "selected_record_index": record_index,
        "selected_payload_offset": route["record"]["source_offset"],
        "selected_window_offset": 0,
    }
    return selected


def _select_authenticated_enrollment_class_precursor(sinf: bytes, registries: list[dict[str, Any]], hardware: bytes, user: int, key_id: int) -> dict[str, Any]:
    if len(registries) != 1 or not registries[0]["registry"]["tree"] or len(registries[0]["data"]) == 0:
        raise SINFError("tagged SIDB selection requires one decoded tree")
    root_cursor = _native_sidb_root_cursor(hardware)
    book = generate_tag_codebook(hardware)
    codes: dict[int, str] = {}
    for semantic, raw in book:
        if len(semantic) != 4:
            raise SINFError("invalid SIDB tag codebook entry")
        if raw in codes:
            raise SINFError("duplicate SIDB tag codebook entry")
        codes[raw] = semantic
    decode = lambda raw: codes.get(raw & 0xFFFFFFFF)
    return _authenticate_tagged_selection(decode, sinf, registries, hardware, root_cursor, user, key_id)


TYPED_ENROLLMENT_ALGORITHM_IDENTITY = bytes.fromhex(
    "a3aa881749848636d88a8b0ec02adb35b77101d0a001dea6a0671696d8595402"
)
TYPED_ENROLLMENT_MODEL_BYTES = 8 + 4 + 4 + 32 + 4 + 4 + 16 + 16 + 16 * 256
CURRENT_SINF_MATERIAL_MASK = bytes([
    0xA3, 0x14, 0x69, 0x2B, 0x4E, 0x24, 0xBA, 0x48, 0xFC, 0x07, 0x9A, 0x34, 0x7E, 0xF2, 0x2A, 0xE5,
])


def _current_sinf_material_from_precursor(precursor: bytes) -> bytes:
    return bytes(precursor[i] ^ CURRENT_SINF_MATERIAL_MASK[i] for i in range(16))


def _current_sinf_model_key_from_precursor(precursor: bytes) -> bytes:
    return bytes(value ^ 0x1B for value in precursor)


def _enrollment_pack_for_precursor(algorithm_identity: bytes, user: int, key_id: int, precursor: bytes) -> bytes:
    model_key = _current_sinf_model_key_from_precursor(precursor)
    pack = bytearray()
    pack += b"FPSENR2\x00"
    pack += struct.pack("<I", 2)
    pack += struct.pack("<I", TYPED_ENROLLMENT_MODEL_BYTES)
    pack += algorithm_identity
    pack += struct.pack("<I", u32(user))
    pack += struct.pack("<I", u32(key_id))
    pack += model_key
    pack += bytes(16)
    pack += bytes(range(256)) * 16
    if len(pack) != TYPED_ENROLLMENT_MODEL_BYTES:
        raise SINFError(f"typed enrollment model has invalid size {len(pack)}")
    return bytes(pack)


def _parse_current_supf_envelope(data: bytes) -> dict[str, Any]:
    if len(data) < 12:
        raise SINFError("SUPF is truncated")
    variant = data[0]
    if variant in (1, 4):
        cursor = 4
        if variant == 1:
            cursor += 20
        if len(data) - cursor < 4:
            raise SINFError("SUPP header is truncated")
        pages = be32(data[cursor:cursor + 4])
        cursor += 4
        if pages == 0 or len(data) - cursor < 4 + 128 or pages > (len(data) - cursor - 4 - 128) // 32:
            raise SINFError("SUPP page records have invalid bounds")
        end = cursor + pages * 32
        certificate_bytes = be32(data[end:end + 4])
        certificate_start = end + 4
        if certificate_bytes == 0 or certificate_bytes != len(data) - certificate_start - 128:
            raise SINFError("SUPP certificate and signature have invalid bounds")
        certificate_end = certificate_start + certificate_bytes
        return {
            "variant": variant, "signed_prefix": data[:end],
            "certificate": data[certificate_start:certificate_end], "signature": data[certificate_end:],
        }
    if variant not in (3, 5):
        raise SINFError(f"SUPF variant {variant} is unsupported")
    outer_end = 8 + be32(data[4:8])
    if outer_end < 12 or outer_end > len(data):
        raise SINFError("SUPF outer payload has invalid bounds")
    architecture_count = be32(data[8:12])
    if architecture_count < 1 or architecture_count > 32:
        raise SINFError("SUPF architecture count is invalid")
    cursor = 12
    for architecture in range(architecture_count):
        if outer_end - cursor < 4:
            raise SINFError(f"SUPF architecture {architecture} length is truncated")
        length = be32(data[cursor:cursor + 4])
        start, end = cursor + 4, cursor + 4 + length
        minimum = 12 + (20 if variant == 3 else 0)
        if length < minimum or end > outer_end:
            raise SINFError(f"SUPF architecture {architecture} has invalid bounds")
        page_count_offset = start + 8 + (20 if variant == 3 else 0)
        page_count = be32(data[page_count_offset:page_count_offset + 4])
        key_bytes = page_count * 32
        if key_bytes > end - (page_count_offset + 4) or page_count_offset + 4 + key_bytes != end:
            raise SINFError(f"SUPF architecture {architecture} page-key geometry is invalid")
        cursor = end
    if cursor != outer_end or len(data) - cursor < 4:
        raise SINFError("SUPF architectures do not fill the signed prefix")
    certificate_bytes = be32(data[cursor:cursor + 4])
    certificate_start, certificate_end = cursor + 4, cursor + 4 + certificate_bytes
    if certificate_bytes < 1 or certificate_end > len(data) or len(data) - certificate_end < 4:
        raise SINFError("SUPF certificate has invalid bounds")
    signature_bytes = be32(data[certificate_end:certificate_end + 4])
    signature_start, signature_end = certificate_end + 4, certificate_end + 4 + signature_bytes
    if signature_bytes < 1 or signature_end != len(data):
        raise SINFError("SUPF signature has invalid bounds")
    return {
        "variant": variant, "signed_prefix": data[:outer_end],
        "certificate": data[certificate_start:certificate_end], "signature": data[signature_start:signature_end],
    }


def _validate_current_supf_files_with_ca(files: dict[str, bytes], authority_n: Optional[int] = None) -> int:
    validated = 0
    for name in sorted(files):
        data = files[name]
        if not (name.endswith(".supf") or name.endswith(".supp")) or len(data) == 0:
            continue
        envelope = _parse_current_supf_envelope(data)
        p_class = name.endswith(".supp")
        if p_class != (envelope["variant"] in (1, 4)):
            raise SINFError(f"keyfile {name} has a variant inconsistent with its class")
        try:
            verify_envelope(
                envelope["variant"], envelope["signed_prefix"], envelope["certificate"],
                envelope["signature"], authority_n,
            )
        except Exception as exc:
            raise SINFError(f"validate {name}: {exc}") from exc
        validated += 1
    if validated == 0:
        raise SINFError("recovery requires one signed keyfile")
    return validated


def _is_current_recovery_file(name: str) -> bool:
    return name.endswith(".sinf") or name.endswith(".supf") or name.endswith(".supp") or name.endswith("SC Info.sidb")


def _selection_source_layouts(source: bytes) -> list[bytes]:
    if (len(source) < SELECTION_SOURCE_PREFIX_BYTES + 16 or
            len(source) > SELECTION_SOURCE_PREFIX_BYTES + 16 * MAXIMUM_MAPPED_SELECTION_MODULUS or
            (len(source) - SELECTION_SOURCE_PREFIX_BYTES) % 16 != 0):
        raise SINFError(f"unsupported selection source size {len(source)}")
    return [source[SELECTION_SOURCE_PREFIX_BYTES:]]


def _current_sidb_container_files(files: dict[str, bytes]) -> list[dict[str, Any]]:
    containers: list[dict[str, Any]] = []
    for name in sorted(files):
        data = files[name]
        if not name.endswith("SC Info.sidb"):
            continue
        if len(data) < 4 or be32(data[:4]) != CURRENT_SIDB_CONTAINER_VERSION:
            continue
        if containers:
            if containers[0]["data"] != data:
                raise SINFError("typed SIDB selection requires one distinct current SIDB container")
            if name < containers[0]["name"]:
                containers[0]["name"] = name
            continue
        containers.append({"name": name, "data": data})
    if not containers:
        raise SINFError("typed SIDB selection found no current SIDB container")
    return containers


def _append_selection_registry_candidates(result, seen, source, container, layout, diagnostics):
    encoded = _decode_selection_sidb_container_with_layout(container["data"], layout)
    layouts = _selection_source_layouts(source)
    if len(layouts[0]) != layout["selector_modulus"] * 16 or layout["selected_slot"] < 0 or layout["selected_slot"] >= layout["selector_modulus"]:
        raise SINFError("invalid current SIDB selected state slot")
    key = _derive_selected_enrollment_key(layouts[0], layout["selected_slot"])
    diagnostics["source_layouts"] += 1
    diagnostics["key_candidates"] += 1
    decoded = _decrypt_selection_sidb_payload_dynamic(encoded, key)
    diagnostics["decoded_bodies"] += 1
    digest = hashlib.sha256(decoded).digest()
    if digest in seen:
        return result
    try:
        registry = _parse_decoded_sidb_registry(decoded, layout["root_cursor"])
    except Exception as exc:
        raise SINFError(f"selected SIDB body has invalid tree geometry: {exc}") from exc
    diagnostics["tree_candidates"] += 1
    seen.add(digest)
    result.append({"registry": registry, "data": decoded})
    if len(result) > MAXIMUM_DECODED_SIDB_REGISTRY_CANDIDATES:
        raise SINFError(f"typed SIDB selection found more than {MAXIMUM_DECODED_SIDB_REGISTRY_CANDIDATES} registry candidates")
    return result


def _selection_diagnostics_string(d: dict[str, int]) -> str:
    return (
        f"containers={d['containers']} container_bytes={d['container_bytes']} codec_bytes={d['codec_bytes']} "
        f"payload_bytes={d['payload_bytes']} source_bytes={d['source_bytes']} iterations={d['outer_iterations']} "
        f"source_layouts={d['source_layouts']} key_candidates={d['key_candidates']} "
        f"decoded_bodies={d['decoded_bodies']} tree_candidates={d['tree_candidates']}"
    )


def _derive_current_selection_registry_candidates_with_evidence(files: dict[str, bytes], hardware: bytes):
    evidence: dict[str, int] = {
        "container_bytes": 0, "codec_bytes": 0, "payload_bytes": 0, "source_bytes": 0,
        "selector_modulus": 0, "selected_slot": 0, "root_cursor": 0, "root_length": 0,
        "root_child_count": 0, "tree_nodes": 0, "registry_records": 0,
    }
    containers = _current_sidb_container_files(files)
    hash_value = hashlib.sha256()
    seen_registries: set[bytes] = set()
    diagnostics = {
        "containers": len(containers), "container_bytes": 0, "codec_bytes": 0, "payload_bytes": 0,
        "source_bytes": 0, "outer_iterations": 0, "source_layouts": 0, "key_candidates": 0,
        "decoded_bodies": 0, "tree_candidates": 0,
    }
    result: list[dict[str, Any]] = []
    reported_iterations = 0
    for container in containers:
        source, layout, iterations = _derive_native_selection_source(container["data"], hardware)
        _validate_sidb_container_authentication(container["data"], source)
        evidence.update({
            "container_bytes": len(container["data"]), "codec_bytes": layout["codec_bytes"],
            "payload_bytes": layout["payload_bytes"], "source_bytes": layout["source_bytes"],
            "selector_modulus": layout["selector_modulus"], "selected_slot": layout["selected_slot"],
            "root_cursor": layout["root_cursor"],
        })
        diagnostics.update({
            "container_bytes": len(container["data"]), "codec_bytes": layout["codec_bytes"],
            "payload_bytes": layout["payload_bytes"], "source_bytes": layout["source_bytes"],
            "outer_iterations": iterations,
        })
        if reported_iterations != 0 and iterations != reported_iterations:
            raise SINFError("typed SIDB selection found mixed container layouts")
        reported_iterations = iterations
        hash_value.update(hashlib.sha256(container["data"]).digest())
        hash_value.update(source)
        result = _append_selection_registry_candidates(result, seen_registries, source, container, layout, diagnostics)
    if not result:
        raise SINFError(f"typed SIDB selection found no decoded registry candidate ({_selection_diagnostics_string(diagnostics)})")
    if len(result) == 1:
        nodes = _parse_decoded_sidb_tree(result[0]["data"], evidence["root_cursor"])
        evidence.update({
            "root_length": nodes[0]["length"], "root_child_count": nodes[0]["child_count"],
            "tree_nodes": len(nodes), "registry_records": len(result[0]["registry"]["records"]),
        })
    return result, hash_value.hexdigest(), reported_iterations, evidence


def _derive_native_selection_source(container: bytes, hardware: bytes):
    layout: dict[str, Any] = {}
    if len(container) < 4 + 13 + SELECTION_SIDB_EXTENDED_TRAILER_BYTES or be32(container[:4]) != CURRENT_SIDB_CONTAINER_VERSION:
        raise SINFError("current SIDB container has an unsupported version or truncated header")
    if len(hardware) != 6:
        raise SINFError("current hardware identity has invalid length")
    table = list(currentOuterInitialTable)
    state = _new_outer_state(hardware)
    state["codec"][4:17] = container[4:17]
    control = {"x1": 0x60319D83, "counter_seed": 0x0A782FEC}
    base = OUTER_TABLE_INITIAL_BASE
    accumulator = 0xAF549E95
    cycles = 0
    maximum_outer_iterations = 4096
    maximum_codec_bytes = (maximum_outer_iterations + 2) // 11
    available = min(maximum_codec_bytes, len(container) - 4 - SELECTION_SIDB_EXTENDED_TRAILER_BYTES)
    for iteration in range(1, 11 * available - 2 + 1):
        next_base = _apply_outer_full_iteration(table, base, state, control)
        if next_base is None:
            raise SINFError(f"typed current outer stage failed (iteration {iteration - 1})")
        base = next_base
        if iteration >= 9 and (iteration - 9) % 11 == 0:
            cycles += 1
            if not _apply_outer_cycle_with_byte(state, container[4 + cycles - 1]):
                raise SINFError(f"typed current outer cycle failed (iteration {iteration})")
            control["x1"] = 0x60319D87
            if cycles >= 14:
                stop, accumulator = _native_outer_stop_step(state["words"], accumulator)
                if stop:
                    body_offset = 4 + cycles
                    body_bytes = len(container) - body_offset - SELECTION_SIDB_EXTENDED_TRAILER_BYTES
                    layout = {
                        "codec_bytes": cycles, "payload_offset": body_offset, "payload_bytes": body_bytes,
                        "outer_iterations": iteration,
                    }
                    if body_bytes <= 0 or body_bytes % SELECTION_SIDB_BLOCK_BYTES != 0 or body_bytes > MAXIMUM_SELECTION_SIDB_PAYLOAD_BYTES:
                        raise SINFError("current SIDB has invalid body geometry")
                    count = u32(0x0976DEC8 ^ (state["optional_word"] >> 4))
                    if count == 0 or count > MAXIMUM_MAPPED_SELECTION_MODULUS:
                        raise SINFError("current SIDB selection modulus is outside mapped profile")
                    root_cursor = _native_sidb_root_cursor(hardware)
                    layout["root_cursor"] = root_cursor
                    layout["selector_modulus"] = int(count)
                    layout["source_bytes"] = SELECTION_SOURCE_PREFIX_BYTES + 16 * layout["selector_modulus"]
                    layout["selected_slot"] = int(container[body_offset - 1]) % layout["selector_modulus"]
                    source = _selection_source_from_outer_state(state, layout["source_bytes"])
                    return source, layout, iteration
    raise SINFError("current SIDB codec did not reach the native exit within its bounded input")


def _read_private_recovery_file(path: str) -> bytes:
    try:
        info = os.lstat(path)
    except OSError as exc:
        raise SINFError(str(exc)) from exc
    if not stat.S_ISREG(info.st_mode) or (info.st_mode & 0o077) != 0:
        raise SINFError(f"recovery input must be a mode-0600 regular file: {path}")
    with open(path, "rb") as handle:
        return handle.read()


def _load_current_recovery_inputs(file_specs: list[str], hardware_path: str) -> tuple[dict[str, bytes], bytes]:
    files: dict[str, bytes] = {}
    for specification in file_specs:
        if "=" not in specification:
            raise SINFError(f"invalid recovery file mapping {specification!r}")
        suffix, path = specification.split("=", 1)
        if not suffix or not path:
            raise SINFError(f"invalid recovery file mapping {specification!r}")
        if not _is_current_recovery_file(suffix):
            continue
        if suffix in files:
            raise SINFError(f"duplicate recovery file mapping {suffix!r}")
        try:
            files[suffix] = _read_private_recovery_file(path)
        except Exception as exc:
            raise SINFError(f"read recovery file {path!r}: {exc}") from exc
    if not hardware_path:
        raise SINFError("recovery requires a hardware identity file")
    try:
        hardware = _read_private_recovery_file(hardware_path)
    except Exception as exc:
        raise SINFError(f"read recovery hardware: {exc}") from exc
    if len(hardware) != 6:
        text = hardware.decode("latin1", "replace").strip().replace(":", "").replace("-", "")
        try:
            hardware = bytes.fromhex(text)
        except ValueError as exc:
            raise SINFError("recovery hardware address must contain six bytes") from exc
    if len(hardware) != 6:
        raise SINFError("recovery hardware address must contain six bytes")
    return files, hardware


def recover_enrollment_model(file_specs: list[str], hardware_path: str, authority_n: Optional[int] = None) -> dict[str, Any]:
    files, hardware = _load_current_recovery_inputs(file_specs, hardware_path)
    _validate_current_supf_files_with_ca(files, authority_n)
    registries, digest, iterations, layout = _derive_current_selection_registry_candidates_with_evidence(files, hardware)
    sinf_entries = [name for name in files if name.endswith(".sinf")]
    if len(sinf_entries) != 1:
        raise SINFError("enrollment model requires exactly one installed SINF")
    sinf = files[sinf_entries[0]]
    user, key_id = _enrollment_sinf_selector(sinf)
    selected = _select_authenticated_enrollment_class_precursor(sinf, registries, hardware, user, key_id)
    pack = _enrollment_pack_for_precursor(TYPED_ENROLLMENT_ALGORITHM_IDENTITY, user, key_id, selected["precursor"])
    route = selected["route_evidence"]
    layout.update({
        "root_version": route["root_version"], "account_version": route["account_version"],
        "type_cursor": route["type_cursor"], "type_length": route["type_length"],
        "sign_cursor": route["sign_cursor"], "sign_length": route["sign_length"],
        "value_cursor": route["value_cursor"], "value_length": route["value_length"],
        "selected_record_index": route["selected_record_index"],
        "selected_payload_offset": route["selected_payload_offset"],
        "selected_window_offset": route["selected_window_offset"],
        "sinf_selector": f"{user:08x}:{key_id:08x}",
    })
    return {
        "enrollment_model": pack, "state_sha256": digest, "iterations": iterations,
        "decoded_registry_candidates": len(registries), "layout": layout,
    }


outerFrontSourceExtras = [
	(103, 60, 143), (58, 15, 98), (13, 137, 53), (135, 92, 8),
	(90, 47, 130), (45, 2, 85), (0, 124, 40), (122, 79, 162),
	(77, 34, 117), (32, 156, 72), (154, 111, 27), (109, 66, 149),
]


ENROLLMENT_CAPTURE_SCHEMA = "unfairplay-native-enrollment-capture-v2"
CANONICAL_ENROLLMENT_SCHEMA = "unfairplay-canonical-enrollment-v1"
CANONICAL_ENROLLMENT_CONTRACT = "macos-current-sinf-v1"
MAXIMUM_SINF_BYTES = 16 << 20


def normalize_installed_app(path: str) -> str:
    if not os.path.isdir(path) or not path.lower().endswith(".app"):
        raise SINFError("installed app path must name an .app directory")
    wrapper = os.path.join(path, "Wrapper")
    if not os.path.isdir(wrapper):
        return path
    try:
        entries = sorted(os.listdir(wrapper))
    except OSError as exc:
        raise SINFError(str(exc)) from exc
    for entry in entries:
        full = os.path.join(wrapper, entry)
        if os.path.isdir(full) and entry.lower().endswith(".app"):
            return full
    raise SINFError("outer app wrapper contains no inner .app")


def read_app_info(app: str) -> tuple[dict[str, str], bytes]:
    path = os.path.join(app, "Info.plist")
    with open(path, "rb") as handle:
        data = handle.read()
    try:
        info = plistlib.loads(data)
    except Exception as exc:
        raise SINFError(f"parse app Info.plist: {exc}") from exc
    if not isinstance(info, dict):
        raise SINFError("parse app Info.plist: expected dictionary")
    bundle = info.get("CFBundleIdentifier")
    executable = info.get("CFBundleExecutable")
    if not isinstance(bundle, str) or not bundle or not isinstance(executable, str) or not executable:
        raise SINFError("app Info.plist lacks bundle identifier or executable")
    if "/" in executable or executable in (".", "..") or "\x00" in executable:
        raise SINFError("app Info.plist executable name is invalid")
    return {"bundle_identifier": bundle, "executable": executable}, data


def select_app_sinf(app: str) -> tuple[str, SINFSelector]:
    directory = os.path.join(app, "SC_Info")
    try:
        entries = sorted(os.listdir(directory))
    except OSError as exc:
        raise SINFError(str(exc)) from exc
    paths = [os.path.join(directory, name) for name in entries
             if not os.path.isdir(os.path.join(directory, name)) and name.lower().endswith(".sinf")]
    if len(paths) != 1:
        raise SINFError(f"installed app must contain exactly one root SINF, found {len(paths)}")
    with open(paths[0], "rb") as handle:
        data = handle.read()
    try:
        selector = parse_sinf_selector(data)
    except Exception as exc:
        raise SINFError(f"parse root SINF: {exc}") from exc
    return paths[0], selector


def installed_app_selector(path: str) -> SINFSelector:
    app = normalize_installed_app(path)
    _, selector = select_app_sinf(app)
    return selector


def _write_private_bytes(path: str, data: bytes) -> dict[str, Any]:
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
    except Exception:
        try:
            os.unlink(path)
        except OSError:
            pass
        raise
    return {"path": path, "bytes": len(data), "sha256": sha256_hex(data), "mode": "0600"}


def _write_private_json(path: str, value: Any) -> None:
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(value, handle, indent=2, ensure_ascii=False)
        handle.write("\n")
        handle.flush()
        os.fsync(handle.fileno())


def _copy_private_file(source: str, destination: str) -> dict[str, Any]:
    info = os.lstat(source)
    if not stat.S_ISREG(info.st_mode):
        raise SINFError(f"capture source is not a regular file: {source}")
    os.makedirs(os.path.dirname(destination), mode=0o700, exist_ok=True)
    hasher = hashlib.sha256()
    size = 0
    with open(source, "rb") as src:
        fd = os.open(destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as dst:
            while True:
                chunk = src.read(1 << 20)
                if not chunk:
                    break
                hasher.update(chunk)
                dst.write(chunk)
                size += len(chunk)
            dst.flush()
            os.fsync(dst.fileno())
    return {"path": destination, "bytes": size, "sha256": hasher.hexdigest(), "mode": "0600"}


def _relative_capture_file(root: str, descriptor: dict[str, Any]) -> dict[str, Any]:
    result = dict(descriptor)
    result["path"] = os.path.relpath(descriptor["path"], root).replace(os.sep, "/")
    return result


def _copy_directory_files(source: str, destination: str, capture_root: str) -> list[dict[str, Any]]:
    if not os.path.exists(source):
        return []
    if not os.path.isdir(source):
        raise SINFError(f"capture state path is not a directory: {source}")
    result: list[dict[str, Any]] = []
    for dirpath, dirnames, filenames in os.walk(source, followlinks=False):
        dirnames.sort()
        filenames.sort()
        for name in list(dirnames) + filenames:
            full = os.path.join(dirpath, name)
            if os.path.islink(full):
                raise SINFError(f"capture state contains a symlink: {full}")
        for name in filenames:
            full = os.path.join(dirpath, name)
            relative = os.path.relpath(full, source)
            copied = _copy_private_file(full, os.path.join(destination, relative))
            result.append(_relative_capture_file(capture_root, copied))
    return result


def _query_system_version(flag: str) -> str:
    output = subprocess.check_output(["/usr/bin/sw_vers", flag], text=True)
    return output.strip()


def _ioreg_hardware_mac(interface_name: str) -> bytes:
    output = subprocess.check_output(
        ["/usr/sbin/ioreg", "-a", "-l", "-r", "-k", "IOMACAddress", "-p", "IOService"],
    )
    try:
        nodes = plistlib.loads(output)
    except Exception as exc:
        raise SINFError(f"parse ioreg output: {exc}") from exc
    if isinstance(nodes, dict):
        roots = [nodes]
    elif isinstance(nodes, list):
        roots = [node for node in nodes if isinstance(node, dict)]
    else:
        raise SINFError("parse ioreg output: expected a dictionary or array of subtrees")

    def visit(node: dict[str, Any], parent: dict[str, Any] | None) -> bytes:
        if node.get("BSD Name") == interface_name and node.get("IOBuiltin") is True:
            if isinstance(parent, dict):
                value = parent.get("IOMACAddress")
                if isinstance(value, (bytes, bytearray)) and len(value) == 6:
                    return bytes(value)
        children = node.get("IORegistryEntryChildren")
        if isinstance(children, list):
            for child in children:
                if isinstance(child, dict):
                    result = visit(child, node)
                    if result:
                        return result
        return b""

    for root in roots:
        mac = visit(root, None)
        if mac:
            return mac
    raise SINFError(f"built-in interface {interface_name} has no six-byte parent IOMACAddress")

def _archive_installed_app(app: str, destination: str) -> dict[str, Any]:
    resolved_app = os.path.realpath(app)
    resolved_dest = os.path.realpath(destination)
    if sys.platform == "darwin":
        resolved_app, resolved_dest = resolved_app.lower(), resolved_dest.lower()
    relative_dest = os.path.relpath(resolved_dest, resolved_app)
    if relative_dest != ".." and not relative_dest.startswith(".." + os.sep):
        raise SINFError("validation archive destination must be outside the installed app")
    os.makedirs(os.path.dirname(destination), mode=0o700, exist_ok=True)
    fd = os.open(destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    raw = os.fdopen(fd, "wb")
    zf = zipfile.ZipFile(raw, "w", allowZip64=True)
    seen: set[str] = set()
    try:
        for dirpath, dirnames, filenames in os.walk(app, followlinks=False):
            dirnames.sort()
            filenames.sort()
            for name in list(dirnames) + filenames:
                full = os.path.join(dirpath, name)
                info = os.lstat(full)
                if stat.S_ISLNK(info.st_mode) or not (stat.S_ISDIR(info.st_mode) or stat.S_ISREG(info.st_mode)):
                    raise SINFError("installed bundle contains a symlink or special file")
                relative = os.path.relpath(full, app)
                if any(ch in relative for ch in "\\:\x00") or relative == ".." or relative.startswith(".." + os.sep):
                    raise SINFError("installed bundle contains an unsafe member name")
                member = "Payload/App.app/" + relative.replace(os.sep, "/")
                is_dir = stat.S_ISDIR(info.st_mode)
                if is_dir:
                    member += "/"
                folded = member.lower()
                if folded in seen:
                    raise SINFError("installed bundle contains case-colliding member names")
                seen.add(folded)
                year = max(1980, min(2107, time.localtime(info.st_mtime).tm_year))
                date_time = tuple([year] + list(time.localtime(info.st_mtime)[1:6]))
                zi = zipfile.ZipInfo(member, date_time=date_time)
                zi.external_attr = (info.st_mode & 0xFFFF) << 16
                zi.create_system = 3
                if is_dir:
                    zi.compress_type = zipfile.ZIP_STORED
                    zf.writestr(zi, b"")
                else:
                    zi.compress_type = zipfile.ZIP_DEFLATED
                    with open(full, "rb") as src, zf.open(zi, "w") as target:
                        shutil.copyfileobj(src, target, 1 << 20)
        zf.close()
        raw.flush()
        os.fsync(raw.fileno())
        raw.close()
    except Exception:
        try:
            zf.close()
        except Exception:
            pass
        try:
            raw.close()
        except Exception:
            pass
        try:
            os.unlink(destination)
        except OSError:
            pass
        raise
    digest = file_sha256(destination)
    return {"path": destination, "bytes": os.path.getsize(destination), "sha256": digest, "mode": "0600"}


def _installed_validation_ipa(app: str, destination: str) -> dict[str, Any]:
    try:
        descriptor = _archive_installed_app(app, destination)
    except Exception as exc:
        raise SINFError(
            f"cannot construct installed-app validation archive: {exc}; pass --ipa with a matching personalized IPA"
        ) from exc
    try:
        inventory = open_ipa_inventory(destination)
        inventory.archive.close()
    except Exception as exc:
        try:
            os.unlink(destination)
        except OSError:
            pass
        raise SINFError(
            f"installed bundle cannot validate encrypted IPA decryption: {exc}; pass --ipa with a matching personalized IPA"
        ) from exc
    return descriptor


def _ipa_root_for_selector(ipa_path: str, selector: SINFSelector) -> str:
    import posixpath
    with zipfile.ZipFile(ipa_path, "r") as archive:
        roots: list[str] = []
        for info in archive.infolist():
            name = info.filename
            if info.is_dir() or not name.lower().endswith(".sinf") or "/SC_Info/" not in name:
                continue
            data = zip_bytes(archive, info)
            try:
                parsed = parse_sinf_selector(data)
            except Exception:
                continue
            if parsed != selector:
                continue
            root = name.split("/SC_Info/")[0]
            roots.append(root)
        if not roots:
            raise SINFError("IPA contains no SINF for the installed app selector")
        unique_roots = sorted(set(roots), key=lambda value: (len(value), value))
        return unique_roots[0]


def collect_enrollment(options: dict[str, Any]) -> dict[str, Any]:
    output_path = options["output"]
    app_path = options["app"]
    if not output_path or not app_path:
        raise SINFError("capture requires app and output paths")
    app = normalize_installed_app(app_path)
    metadata, info_data = read_app_info(app)
    sinf_path, selector = select_app_sinf(app)
    system_state = options.get("system_state_path") or "/private/var/db/fpsd/SC Info"
    shared_state = options.get("shared_state_path") or "/Users/Shared/SC Info"
    adi_path = options.get("adi_path") or "/private/var/db/fpsd/adi"
    interface = options.get("interface") or "en0"
    product_version = options.get("product_version") or _query_system_version("-productVersion")
    build_version = options.get("build_version") or _query_system_version("-buildVersion")
    os.mkdir(output_path, 0o700)
    files: list[dict[str, Any]] = []
    support = {
        "profile": "macos-current", "build": build_version, "status": "unverified",
        "recovery": True, "end_to_end_decryption": True,
    }
    mac = options.get("mac_address")
    if mac:
        mac = bytes(mac)
    else:
        mac = _ioreg_hardware_mac(interface)
    if len(mac) != 6:
        raise SINFError("capture hardware IOMACAddress must contain 6 bytes")
    hardware = _relative_capture_file(output_path, _write_private_bytes(os.path.join(output_path, "hardware", "iomac.bin"), mac))
    files.append(hardware)
    files.append(_relative_capture_file(output_path, _write_private_bytes(os.path.join(output_path, "app", "Info.plist"), info_data)))
    files.append(_relative_capture_file(output_path, _copy_private_file(os.path.join(app, metadata["executable"]), os.path.join(output_path, "app", "executable"))))
    license_files = _copy_directory_files(os.path.join(app, "SC_Info"), os.path.join(output_path, "app", "SC_Info"), output_path)
    files.extend(license_files)
    for source, destination in (
        (system_state, os.path.join(output_path, "state", "fpsd-sc-info")),
        (shared_state, os.path.join(output_path, "state", "shared-sc-info")),
        (adi_path, os.path.join(output_path, "state", "adi")),
    ):
        try:
            captured = _copy_directory_files(source, destination, output_path)
        except Exception as exc:
            raise SINFError(f"capture state {source}: {exc}") from exc
        files.extend(captured)
    if len(files) == 3 + len(license_files):
        raise SINFError("capture found no native FairPlay state files")
    ipa_source = "provided"
    ipa_path_option = options.get("ipa_path") or ""
    ipa_path = os.path.join(output_path, "ipa", "App.ipa")
    if ipa_path_option:
        copied = _copy_private_file(ipa_path_option, ipa_path)
    else:
        ipa_source = "installed-app"
        copied = _installed_validation_ipa(app, ipa_path)
    copied = _relative_capture_file(output_path, copied)
    files.append(copied)
    ipa_root = _ipa_root_for_selector(ipa_path, selector)
    target_member = ipa_root + "/SC_Info/" + metadata["executable"] + ".sinf"
    with zipfile.ZipFile(ipa_path, "r") as archive:
        if target_member not in archive.namelist():
            raise SINFError(f"IPA has no target SINF {target_member!r}")
        target_sinf = zip_bytes(archive, archive.getinfo(target_member))
    try:
        target_selector = parse_sinf_selector(target_sinf)
    except Exception as exc:
        raise SINFError("IPA target SINF selector mismatch") from exc
    if target_selector != selector:
        raise SINFError("IPA target SINF selector mismatch")
    target_file = _relative_capture_file(output_path, _write_private_bytes(os.path.join(output_path, "ipa", "App.sinf"), target_sinf))
    files.append(target_file)
    manifest: dict[str, Any] = {
        "schema": ENROLLMENT_CAPTURE_SCHEMA,
        "created_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "product_version": product_version, "build_version": build_version,
        "enrollment_support": support,
        "hardware_iomac": hardware,
        "app": {
            "bundle_identifier": metadata["bundle_identifier"], "executable": metadata["executable"],
            "executable_path": os.path.join(app, metadata["executable"]),
            "selector": {"user": selector.user, "key": selector.key},
            "selector_id": f"{selector.user:08x}:{selector.key:08x}",
            "sinf_path": "app/SC_Info/" + os.path.basename(sinf_path),
            "target_sinf_path": target_file["path"], "ipa_member_root": ipa_root,
        },
        "ipa": copied, "ipa_source": ipa_source, "files": files,
    }
    if ipa_source == "installed-app":
        manifest["warnings"] = ["validation IPA was reconstructed from the installed iOS bundle; it is not the original Store download"]
    _write_private_json(os.path.join(output_path, "manifest.json"), manifest)
    _restore_sudo_ownership_tree(output_path)
    return manifest


def _restore_sudo_ownership(paths: list[str] | None = None, tree: str | None = None) -> None:
    if os.geteuid() != 0:
        return
    uid_text, gid_text = os.environ.get("SUDO_UID", ""), os.environ.get("SUDO_GID", "")
    if not uid_text or not gid_text:
        return
    try:
        uid, gid = int(uid_text), int(gid_text)
    except ValueError as exc:
        raise SINFError("invalid SUDO_UID/SUDO_GID") from exc
    if uid < 0 or gid < 0:
        raise SINFError("invalid SUDO_UID/SUDO_GID")
    if tree is not None:
        for dirpath, dirnames, filenames in os.walk(tree, followlinks=False):
            for name in [""] + dirnames + filenames:
                current = dirpath if name == "" else os.path.join(dirpath, name)
                if os.path.islink(current):
                    raise SINFError(f"refusing to change ownership through symlink: {current}")
                os.chown(current, uid, gid)
    for path in paths or []:
        os.chown(path, uid, gid)


def _restore_sudo_ownership_tree(tree: str) -> None:
    _restore_sudo_ownership(tree=tree)


def _capture_file_path(capture_path: str, relative: str) -> str:
    if not relative or relative.startswith("/") or "\\" in relative or "\x00" in relative:
        raise SINFError(f"unsafe capture file path {relative!r}")
    parts = relative.split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise SINFError(f"unsafe capture file path {relative!r}")
    full = os.path.join(capture_path, *parts)
    if not os.path.realpath(full).startswith(os.path.realpath(capture_path) + os.sep):
        raise SINFError(f"capture file escapes its root: {relative!r}")
    return full


def load_enrollment_capture(capture_path: str, verify: bool = True) -> dict[str, Any]:
    info = os.stat(capture_path)
    if not stat.S_ISDIR(info.st_mode) or (info.st_mode & 0o077) != 0:
        raise SINFError(f"capture directory must be private: {capture_path}")
    manifest_path = os.path.join(capture_path, "manifest.json")
    manifest_info = os.lstat(manifest_path)
    if not stat.S_ISREG(manifest_info.st_mode) or (manifest_info.st_mode & 0o077) != 0:
        raise SINFError("capture manifest must be a private regular file")
    with open(manifest_path, "rb") as handle:
        manifest = json.loads(handle.read().decode("utf-8"))
    if manifest.get("schema") != ENROLLMENT_CAPTURE_SCHEMA:
        raise SINFError(f"unsupported capture schema {manifest.get('schema')!r}")
    if manifest.get("ipa_source") not in ("installed-app", "provided"):
        raise SINFError("capture has invalid IPA source")
    app = manifest.get("app") or {}
    if not isinstance(app.get("executable"), str) or not app.get("executable"):
        raise SINFError("capture manifest has no executable")
    if not isinstance(manifest.get("hardware_iomac"), dict) or not isinstance(manifest.get("files"), list):
        raise SINFError("capture manifest is incomplete")
    if verify:
        for descriptor in manifest["files"]:
            if not isinstance(descriptor, dict) or not isinstance(descriptor.get("path"), str):
                raise SINFError("capture manifest has invalid file descriptor")
            full = _capture_file_path(capture_path, descriptor["path"])
            entry = os.lstat(full)
            if not stat.S_ISREG(entry.st_mode) or (entry.st_mode & 0o077) != 0:
                raise SINFError(f"capture file is not a private regular file: {descriptor['path']}")
            with open(full, "rb") as handle:
                data = handle.read()
            actual_sha = sha256_hex(data)
            size = len(data)
            data = b""
            if size != descriptor.get("bytes") or actual_sha != descriptor.get("sha256"):
                raise SINFError(f"capture file does not match manifest: {descriptor['path']}")
    return manifest


def normalize_enrollment_capture(capture_path: str, manifest: dict[str, Any]) -> dict[str, Any]:
    files = {descriptor["path"]: descriptor for descriptor in manifest["files"]}
    app = manifest["app"]
    selector = SINFSelector(int(app["selector"]["user"]), int(app["selector"]["key"]))
    selector_id = f"{selector.user:08x}:{selector.key:08x}"
    if app.get("selector_id") != selector_id:
        raise SINFError("capture selector identifier is inconsistent")
    if "app/executable" not in files:
        raise SINFError("capture has no installed executable")
    hardware_rel = manifest["hardware_iomac"].get("path")
    if hardware_rel not in files or files[hardware_rel]["sha256"] != manifest["hardware_iomac"]["sha256"]:
        raise SINFError("capture has no verified hardware identity descriptor")
    hardware_path = _capture_file_path(capture_path, hardware_rel)
    with open(hardware_path, "rb") as handle:
        hardware = handle.read()
    if len(hardware) != 6:
        raise SINFError("canonical hardware identity must contain six bytes")

    def read_capture(relative: str) -> bytes:
        with open(_capture_file_path(capture_path, relative), "rb") as handle:
            return handle.read()

    installed_rel = app["sinf_path"]
    if installed_rel not in files:
        raise SINFError("capture has no installed SINF descriptor")
    installed_data = read_capture(installed_rel)
    installed_info = inspect_sinf(installed_data)
    if installed_info.selector != selector:
        raise SINFError("installed SINF selector does not match capture manifest")
    if not installed_info.current_layout:
        raise SINFError("installed SINF does not use the current layout")
    target_rel = app.get("target_sinf_path") or ""
    if target_rel:
        if target_rel not in files:
            raise SINFError("capture has no target SINF descriptor")
        target_data = read_capture(target_rel)
        if inspect_sinf(target_data).selector != selector:
            raise SINFError("target SINF selector does not match capture manifest")

    executable_name = app["executable"]
    supfs: list[dict[str, Any]] = []
    sidbs: list[dict[str, Any]] = []
    auxiliary: list[dict[str, Any]] = []
    state_files: list[dict[str, Any]] = []
    mappings: list[str] = []
    base_sinf = installed_rel.rsplit("/", 1)[-1]
    mappings.append(f"{base_sinf}={_capture_file_path(capture_path, installed_rel)}")
    state_mapping_count = 0
    supf_mapping_names = {
        executable_name + ".supf", executable_name + ".v5.supf",
        executable_name + ".supp", executable_name + ".v4.supp",
    }
    for captured in sorted(files):
        if captured == installed_rel:
            continue
        local = _capture_file_path(capture_path, captured)
        if captured.startswith("app/SC_Info/"):
            name = captured[len("app/SC_Info/"):]
            role, virtual_path = "license-auxiliary", name
        elif captured.startswith("state/fpsd-sc-info/"):
            name = captured[len("state/fpsd-sc-info/"):]
            role, virtual_path = "fpsd-state", "/var/db/fpsd/SC Info/" + name
        elif captured.startswith("state/shared-sc-info/"):
            name = captured[len("state/shared-sc-info/"):]
            role, virtual_path = "shared-state", "/Users/Shared/SC Info/" + name
        elif captured.startswith("state/adi/"):
            name = captured[len("state/adi/"):]
            role, virtual_path = "adi-state", "/var/db/fpsd/adi/" + name
        else:
            continue
        lower_name = name.lower()
        base = name.rsplit("/", 1)[-1]
        base_lower = base.lower()
        file_entry = {"role": role, "capture_path": captured, "virtual_path": virtual_path, "local_path": local}
        if base_lower.endswith(".supf") or captured.endswith(".supp"):
            data = read_capture(captured)
            if virtual_path.endswith(".supp"):
                parsed_variant, records, _ = parse_supp_with_ca(data, None)
                supfs.append({"file": file_entry, "variant": parsed_variant, "file_origin_pages": len(records)})
            else:
                if len(data) < 1:
                    raise SINFError(f"parse {captured}: SUPF is truncated")
                parsed = parse_supf(data)
                supfs.append({
                    "file": file_entry, "variant": data[0],
                    "architectures": [{"cpu_type": a.cpu_type, "cpu_subtype": a.cpu_subtype, "pages": len(a.records)} for a in parsed.architectures],
                })
        elif base_lower == "sc info.sidb":
            data = read_capture(captured)
            if len(data) < 4:
                raise SINFError(f"SIDB {captured} is truncated")
            version = be32(data[:4])
            sidbs.append({"file": file_entry, "version": version, "format": "macos-sidb-v7000b" if version == 0x0007000B else "unknown"})
        elif role == "license-auxiliary":
            auxiliary.append(file_entry)
        else:
            state_files.append(file_entry)
        if role == "fpsd-state" and base_lower == "sc info.sidb":
            mappings.append(f"{virtual_path}={local}")
            state_mapping_count += 1
        elif base in supf_mapping_names and captured.startswith("app/SC_Info/"):
            mappings.append(f"{name}={local}")
        elif role == "fpsd-state" and base_lower.startswith("sc info."):
            mappings.append(f"{virtual_path}={local}")
            state_mapping_count += 1
    if not supfs:
        raise SINFError("canonical input has no valid SUPF or SUPP key file")
    if not sidbs:
        raise SINFError("canonical input has no SIDB state")
    supfs.sort(key=lambda item: item["file"]["virtual_path"])
    sidbs.sort(key=lambda item: item["file"]["virtual_path"])
    auxiliary.sort(key=lambda item: item["virtual_path"])
    state_files.sort(key=lambda item: item["virtual_path"])
    warnings = [f"SIDB {item['file']['capture_path']} has unrecognized version {item['version']:#08x}"
                for item in sidbs if item["format"] == "unknown"]
    canonical: dict[str, Any] = {
        "schema": CANONICAL_ENROLLMENT_SCHEMA, "contract": CANONICAL_ENROLLMENT_CONTRACT,
        "selector": {"user": selector.user, "key": selector.key},
        "selector_id": selector_id, "executable_name": executable_name,
        "installed_sinf_file": {"capture_path": installed_rel, "virtual_path": base_sinf},
        "supfs": supfs, "sidbs": sidbs, "auxiliary_licenses": auxiliary,
        "state_files": state_files, "recovery_ready": True, "warnings": warnings,
    }
    fingerprint = hashlib.sha256(json.dumps(canonical, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()
    canonical["fingerprint_sha256"] = fingerprint
    mappings = sorted(set(mappings))
    return {
        "canonical": canonical, "fingerprint_sha256": fingerprint,
        "mappings": mappings, "state_mapping_count": state_mapping_count,
        "hardware_path": hardware_path,
    }


def _install_credential(path: str, model: bytes) -> bool:
    absolute = os.path.abspath(path)
    parent = os.path.dirname(absolute)
    if not os.path.isdir(parent):
        raise SINFError(f"credential output directory: {parent}")
    if os.path.lexists(absolute):
        info = os.lstat(absolute)
        if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode):
            raise SINFError(f"credential path is not a regular file: {absolute}")
        try:
            with open(absolute, "rb") as handle:
                existing = handle.read()
            if existing == model:
                os.chmod(absolute, 0o600)
                _restore_sudo_ownership([absolute])
                return True
        except OSError:
            pass
    fd, temporary = tempfile.mkstemp(prefix=".credential-", suffix=".tmp", dir=parent)
    try:
        os.chmod(temporary, 0o600)
        with os.fdopen(fd, "wb") as handle:
            handle.write(model)
            handle.flush()
            os.fsync(handle.fileno())
        destination_parent = os.path.dirname(absolute)
        if os.path.lexists(absolute):
            backup_dir = tempfile.mkdtemp(prefix=".credential-backup-", dir=destination_parent)
            backup = os.path.join(backup_dir, "previous")
            os.link(absolute, backup)
            try:
                os.replace(temporary, absolute)
            except Exception:
                os.unlink(backup)
                os.rmdir(backup_dir)
                raise
            os.unlink(backup)
            os.rmdir(backup_dir)
        else:
            os.link(temporary, absolute)
            os.unlink(temporary)
        os.chmod(absolute, 0o600)
        _restore_sudo_ownership([absolute])
        return False
    except Exception:
        if os.path.exists(temporary):
            try:
                os.unlink(temporary)
            except OSError:
                pass
        raise


def recover_from_capture(capture_path: str, output_path: str, keep_work: bool = False, progress=None) -> dict[str, Any]:
    manifest = load_enrollment_capture(capture_path, True)
    if manifest.get("ipa") is None:
        raise SINFError("capture has no matching personalized IPA")
    validation_source = manifest.get("ipa_source") or "provided"
    canonical = normalize_enrollment_capture(capture_path, manifest)
    if not canonical["canonical"].get("recovery_ready"):
        raise SINFError("canonical enrollment input is not recovery-ready")
    out_dir = os.path.realpath(output_path)
    if os.path.realpath(capture_path).startswith(out_dir + os.sep):
        raise SINFError("recovery output must be outside the capture")
    os.mkdir(output_path, 0o700)
    if progress:
        progress("profile=minimal-current-sinf phase=derive-enrollment")
    recovered = recover_enrollment_model(canonical["mappings"], canonical["hardware_path"])
    if recovered["layout"].get("sinf_selector") != manifest["app"]["selector_id"]:
        raise SINFError("recovered SINF selector does not match capture manifest")
    model = recovered["enrollment_model"]
    candidate = os.path.join(output_path, "fairplay-enrollment.candidate.bin")
    _write_private_bytes(candidate, model)
    if progress:
        progress("profile=minimal-current-sinf phase=validate-ipa")
    ipa = os.path.join(capture_path, *manifest["ipa"]["path"].split("/"))
    try:
        result = decrypt_ipa({
            "input": ipa, "output": os.path.join(output_path, "App.decrypted.ipa"),
            "report": os.path.join(output_path, "App.decrypted.json"),
            "model": candidate, "force": False, "strip_account_data": False,
        })
    except Exception as exc:
        raise SINFError(f"validate recovered enrollment: {exc}") from exc
    enrollment = os.path.join(output_path, "fairplay-enrollment.bin")
    os.link(candidate, enrollment)
    os.unlink(candidate)
    summary = {
        "schema": "unfairplay-enrollment-recovery-v1", "success": True,
        "selector": manifest["app"]["selector_id"],
        "enrollment_status": (manifest.get("enrollment_support") or {}).get("status", ""),
        "validation_basis": (manifest.get("enrollment_support") or {}).get("validation_basis", ""),
        "evaluator_profile": "typed-current-enrollment",
        "portable_semantic_evaluator": True,
        "canonical_contract": CANONICAL_ENROLLMENT_CONTRACT,
        "canonical_input_sha256": canonical["fingerprint_sha256"],
        "enrollment_model": enrollment,
        "decrypted_ipa": result["OutputPath"], "decrypted_ipa_sha256": result["OutputSHA256"],
        "encrypted_images": result["EncryptedImages"], "decrypted_pages": result["DecryptedPages"],
        "input_profile": "minimal-current-sinf", "plaintext_verified": result["PlaintextVerified"],
        "recovery_iterations": recovered["iterations"], "recovery_state_sha256": recovered["state_sha256"],
        "decoded_registry_candidates": recovered["decoded_registry_candidates"],
        "recovery_layout": recovered["layout"], "validation_source": validation_source,
        "promotion_gate": "complete-sinf-and-ipa-validation", "reference_code_source": "typed-python",
    }
    document = os.path.join(output_path, "recovery-report.json")
    _write_private_json(document, summary)
    return {"summary": summary, "credential_path": enrollment}


def setup_run(app_path: str, ipa_path: str, credential_path: str, interface: str = "en0", keep_work: bool = False, progress=None) -> dict[str, Any]:
    work = tempfile.mkdtemp(prefix="fairplay-setup-")
    os.chmod(work, 0o700)
    capture = os.path.join(work, "capture")
    recovery_out = os.path.join(work, "recovery")
    try:
        if progress:
            progress("phase=capture")
        collect_enrollment({"app": app_path, "ipa_path": ipa_path, "output": capture, "interface": interface})
        if progress:
            progress("phase=recover")
        result = recover_from_capture(capture, recovery_out, keep_work=True, progress=progress)
        with open(result["credential_path"], "rb") as handle:
            model = handle.read()
        reused = _install_credential(credential_path, model)
        summary = dict(result["summary"])
        summary["credential"] = credential_path
        summary["credential_reused"] = reused
        summary["capture"] = capture if keep_work else ""
        summary["work_dir"] = work if keep_work else ""
        if not keep_work:
            shutil.rmtree(work, ignore_errors=True)
        return {"summary": summary, "credential_path": credential_path}
    except Exception:
        if not keep_work:
            shutil.rmtree(work, ignore_errors=True)
        raise


BASE_DIR = os.path.dirname(os.path.abspath(__file__))
CREDENTIAL_PATH = os.path.join(BASE_DIR, "credential.bin")
CLI_VERSION = "dev"
PYTHON_FILE_NAME = os.path.basename(os.path.abspath(__file__))


def _resolve_script_path(value: str) -> str:
    value = value.strip().strip("\"'").replace("\\ ", " ")
    if value.startswith("~/"):
        value = os.path.join(os.path.expanduser("~"), value[2:])
    if not os.path.isabs(value):
        value = os.path.join(BASE_DIR, value)
    return os.path.normpath(value)


def ipa_selectors(ipa_path: str) -> list[SINFSelector]:
    with zipfile.ZipFile(ipa_path, "r") as archive:
        selectors: list[SINFSelector] = []
        seen: set[SINFSelector] = set()
        for info in archive.infolist():
            if info.is_dir() or not info.filename.lower().endswith(".sinf"):
                continue
            if info.file_size > MAXIMUM_SINF_BYTES:
                raise SINFError(f'SINF "{info.filename}" exceeds the size limit')
            data = zip_bytes(archive, info)
            if len(data) > MAXIMUM_SINF_BYTES:
                raise SINFError(f'SINF "{info.filename}" exceeds the size limit')
            try:
                selector = parse_sinf_selector(data)
            except Exception as exc:
                raise SINFError(f"{info.filename}: {exc}") from exc
            if selector not in seen:
                seen.add(selector)
                selectors.append(selector)
        return selectors


def _account_mismatch_error(source: str, source_selector: str, ipa_selector: str) -> SINFError:
    return SINFError(
        f"该 IPA 与 {source} 不是同一个 App Store 账号（SINF selector 不一致：{source}={source_selector}，IPA={ipa_selector}）。"
        f"请全程使用同一个 App Store 账号下载的 .app 与 IPA；如需切换账号，请删除 {CREDENTIAL_PATH} 后重新运行脚本"
    )


def _verify_account(source: str, selector: SINFSelector, ipa_path: str) -> None:
    for candidate in ipa_selectors(ipa_path):
        if candidate != selector:
            raise _account_mismatch_error(source, f"{selector.user:08x}:{selector.key:08x}",
                                          f"{candidate.user:08x}:{candidate.key:08x}")


def _restore_sudo_ownership_if_needed(*paths: str) -> None:
    if os.geteuid() != 0:
        return
    try:
        uid, gid = int(os.environ.get("SUDO_UID", "")), int(os.environ.get("SUDO_GID", ""))
    except ValueError:
        return
    for path in paths:
        try:
            os.chown(path, uid, gid)
        except OSError as exc:
            sys.stderr.write(f"warning: cannot restore ownership of {path}: {exc}\n")


def _progress(line: str) -> None:
    sys.stderr.write(f"recovery build={CLI_VERSION} {line}\n")
    sys.stderr.flush()


try:
    if len(sys.argv) < 2:
        sys.stderr.write(f"用法：python3 {PYTHON_FILE_NAME} 任意.ipa\n")
        raise SystemExit(2)
    if len(sys.argv) > 2:
        sys.stderr.write(f"只需要传入一个 .ipa 文件：python3 {PYTHON_FILE_NAME} 任意.ipa\n")
        raise SystemExit(2)

    ipa_path = _resolve_script_path(sys.argv[1])
    if not ipa_path.lower().endswith(".ipa"):
        raise SINFError(f"输入文件必须是 .ipa：{ipa_path}")
    if not os.path.exists(ipa_path):
        alt = os.path.abspath(sys.argv[1])
        if os.path.exists(alt):
            ipa_path = alt
        else:
            raise SINFError(f"无法访问 IPA：{ipa_path}")
    if os.path.isdir(ipa_path):
        raise SINFError(f"输入路径是目录，不是 .ipa 文件：{ipa_path}")

    if not os.path.exists(CREDENTIAL_PATH):
        sys.stderr.write(
            f"未在 {BASE_DIR} 找到 credential.bin。\n"
            "请输入从 iPhone/iPad App Store 下载的 app 所在的 .app 路径（内部为 Wrapper 结构），例如：\n"
            "  /Applications/酷狗概念版.app\n"
            "> "
        )
        sys.stderr.flush()
        line = sys.stdin.readline().strip()
        if not line:
            raise SINFError("未提供 .app 路径")
        app_path = _resolve_script_path(line)
        if not os.path.isdir(app_path) or not app_path.lower().endswith(".app"):
            raise SINFError(f"路径必须是 App Store 的 .app 目录：{app_path}")
        if os.geteuid() != 0:
            raise SINFError(f"首次生成 credential.bin 需要 sudo 权限，请使用：sudo python3 {os.path.abspath(__file__)} {sys.argv[1]}")
        _verify_account(".app", installed_app_selector(app_path), ipa_path)
        sys.stderr.write(f"未找到 credential.bin，正在使用 {app_path} 生成...\n")
        sys.stderr.flush()
        setup_run(app_path, "", CREDENTIAL_PATH, "en0", False, _progress)
        sys.stderr.write(f"已生成 {CREDENTIAL_PATH}\n")
        sys.stderr.flush()

    model_selector = read_enrollment_model_selector(CREDENTIAL_PATH)
    _verify_account(CREDENTIAL_PATH, model_selector, ipa_path)

    stem = ipa_path[:-len(os.path.splitext(ipa_path)[1])]
    output = stem + ".decrypted.ipa"
    report = stem + ".decrypted.json"
    try:
        result = decrypt_ipa({
            "input": ipa_path, "output": output, "report": report, "model": CREDENTIAL_PATH,
            "force": True, "strip_account_data": False,
        })
        # 启动器不需要保留解密报告：生成后立即删除，避免在 Downloads/dump 中残留
        # “1467190251-7.3.0.decrypted.json”这类文件。
        try:
            os.unlink(report)
        except OSError:
            pass
    except AccountMismatchError as exc:
        raise SINFError(
            "解密失败：该 IPA 与当前凭据不是同一个 App Store 账号，或凭据无法认证该 IPA。"
            f"请全程使用同一个 App Store 账号下载的 .app 与 IPA。原始错误：{exc}"
        ) from exc
    _restore_sudo_ownership_if_needed(output, report)
    print(json.dumps(result, indent=2, ensure_ascii=False))
except (SINFError, OSError, ValueError, KeyError, zipfile.BadZipFile) as exc:
    sys.stderr.write(f"error: {exc}\n")
    raise SystemExit(1)
