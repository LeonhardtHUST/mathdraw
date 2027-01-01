"""Schemas and bounded figure-stream v1 checks; no Core RPC handles are exposed."""
import json
import math
import re

MCP = "2025-11-25"
CONTROL, CHUNK, INPUT, ROWS, OUTPUT = 8192, 262144, 4194304, 100000, 16777216
LINE = 32768
SESSION_FILES, SESSION_BYTES = 64, 128 * 1024 * 1024
KINDS = {"polyline2d": 16, "segments2d": 32, "triangles2d-scalar": 56}
MEDIA = {"svg": "image/svg+xml", "pdf": "application/pdf"}
CAPS = {"ok": True, "protocol": "mathdraw.figure-stream", "version": 1, "encoding": "f64le",
        "kinds": list(KINDS), "formats": list(MEDIA), "limits": {
            "maxControlBytes": CONTROL, "maxChunkBytes": CHUNK, "maxInputBytes": INPUT,
            "maxRows": ROWS, "maxOutputBytes": OUTPUT, "maxInFlight": 1}}

class Failure(Exception):
    """A safe, machine-readable error without private paths or runtime output."""
    def __init__(self, code, message):
        super().__init__(message)
        self.code, self.message = code, message

def require(ok, code="INVALID_ARGUMENTS", message="Arguments do not match the advertised schema."):
    if not ok:
        raise Failure(code, message)

def parse(raw):
    def strict_pairs(pairs):
        obj = dict(pairs)
        if len(obj) != len(pairs):
            raise ValueError("duplicate field")
        return obj

    def bad(_):
        raise ValueError("non-finite number")

    return json.loads(raw.decode("utf-8"), object_pairs_hook=strict_pairs, parse_constant=bad)

def encode(obj):
    return json.dumps(obj, ensure_ascii=True, allow_nan=False, separators=(",", ":")).encode("ascii")

def same(a, b):
    """JSON equality preserving booleans, unlike Python's True == 1."""
    if type(a) in (int, float) and type(b) in (int, float):
        return a == b
    if type(a) is not type(b):
        return False
    if isinstance(a, dict):
        return a.keys() == b.keys() and all(same(a[k], b[k]) for k in a)
    if isinstance(a, list):
        return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
    return a == b

def keys(obj, expected):
    return isinstance(obj, dict) and set(obj) == set(expected)

def matches(v, pattern):
    return isinstance(v, str) and bool(re.fullmatch(pattern, v, re.ASCII))

HEX = "[0-9a-f]{64}"
REF = "[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}"
ART = "[0-9a-f]{32}"
TUPLE = {"type": "array", "minItems": 2, "maxItems": 2, "items": {"type": "number"}}
UNIT = {"type": "string", "minLength": 1, "maxLength": 24}
SHA = {"type": "string", "pattern": "^" + HEX + "$"}

def obj(properties, required=None):
    return {"type": "object", "properties": properties, "required": list(properties if required is None else required),
            "additionalProperties": False}

BASE = {"version": {"const": 1}, "kind": {"enum": list(KINDS)}, "format": {"enum": list(MEDIA)},
        "rows": {"type": "integer", "minimum": 1, "maximum": ROWS}, "sha256": SHA,
        "sizePt": TUPLE, "xRange": TUPLE, "yRange": TUPLE, "xUnit": UNIT, "yUnit": UNIT}
SCALAR = {"valueRange": TUPLE, "valueUnit": UNIT}
FIGURE = obj({**BASE, **SCALAR}, BASE)
FIGURE.update({"if": {"properties": {"kind": {"const": "triangles2d-scalar"}}},
               "then": {"required": list(SCALAR)}, "else": {"not": {"anyOf": [{"required": [k]} for k in SCALAR]}}})
TOOLS = [
    {"name": "mathdraw_capabilities", "description": "Probe the installed worker. Return supported primitives, row layouts and limits.", "inputSchema": obj({})},
    {"name": "mathdraw_render", "description": "Render a SHA-pinned f64le dataset from inputs/<dataRef>.f64le. No inline points. Supply figure-stream v1 ranges and literal units. Triangle scalar is per cell only.", "inputSchema": obj({"dataRef": {"type": "string", "pattern": "^" + REF + "$"}, "figure": FIGURE})},
    {"name": "mathdraw_artifact_verify", "description": "Recheck this session's saved receipt and artifact bytes against the caller's expected SHA-256. Not structural or mathematical verification.", "inputSchema": obj({"artifactRef": {"type": "string", "pattern": "^" + ART + "$"}, "sha256": SHA})}]

def pair(values):
    require(isinstance(values, list) and len(values) == 2)
    for n in values:
        require(type(n) in (float, int) and abs(n) <= float.fromhex("0x1.fffffffffffffp1023"))
        require(math.isfinite(n) and float(n) == n)
    return values

def validate(args):
    require(keys(args, ["dataRef", "figure"]) and matches(args["dataRef"], REF))
    f = args["figure"]
    require(isinstance(f, dict) and isinstance(f.get("kind"), str) and f["kind"] in KINDS)
    triangle = f["kind"] == "triangles2d-scalar"
    require(keys(f, set(BASE) | (set(SCALAR) if triangle else set())))
    require(type(f["version"]) is int and f["version"] == 1 and isinstance(f["format"], str) and f["format"] in MEDIA)
    rows, width = f["rows"], KINDS[f["kind"]]
    require(type(rows) is int and (2 if f["kind"] == "polyline2d" else 1) <= rows <= min(ROWS, INPUT // width))
    require(matches(f["sha256"], HEX))
    w, h = pair(f["sizePt"])
    require(144 <= w <= 4096 and 96 <= h <= 4096)
    for axis in (["x", "y", "value"] if triangle else ["x", "y"]):
        lo, hi = pair(f[axis + "Range"])
        require(lo < hi and math.isfinite(float(hi) - float(lo)))
        unit = f[axis + "Unit"]
        require(matches(unit, r"[a-zA-Z0-9/.*^()%_µΩ°·²³−-]+") and len(unit.encode("utf-8")) <= 24)
    return f, width
