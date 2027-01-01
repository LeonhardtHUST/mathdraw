"""Run as a real MCP stdio client. Set MATHDRAW_TEST_BIN to require native coverage."""
import hashlib
import json
import os
import select
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

ADAPTER = Path(__file__).resolve().parents[1] / "mathdraw_mcp"
DEFAULT_NATIVE = ADAPTER.parents[1] / "target" / "debug" / "mathdraw"
NATIVE = os.environ.get("MATHDRAW_TEST_BIN") or (str(DEFAULT_NATIVE) if DEFAULT_NATIVE.is_file() else None)
VERSION = "2025-11-25"
TOOL = "mathdraw_render"
CAPS = "mathdraw_capabilities"
VERIFY = "mathdraw_artifact_verify"

# Controlled worker; values and receipt are deliberately independent of adapter implementation.
MOCK = r'''
import json, sys, hashlib, time
from pathlib import Path
assert sys.argv[1:] == ["figure-stream"]
mode = Path(__file__).with_suffix(".mode").read_text()
def reply(**d):
    print(json.dumps({"ok":True, **d}),flush=True)
def sha(b): return hashlib.sha256(b).hexdigest()
f, raw, media = None, bytearray(), {"svg":"image/svg+xml","pdf":"application/pdf"}
for line in sys.stdin.buffer:
    h = json.loads(line)
    if h["op"] == "capabilities":
        caps = dict(protocol="mathdraw.figure-stream", version=0 if mode=="old" else 1, encoding="f64le",
                    kinds=["polyline2d","segments2d","triangles2d-scalar"], formats=["svg","pdf"],
                    limits={"maxControlBytes":8192,"maxChunkBytes":262144,"maxInputBytes":4194304,
                            "maxRows":100000,"maxOutputBytes":16777216,"maxInFlight":1})
        if mode != "legacy":
            caps["kinds"].append("triangles2d-vertex-scalar")
            caps["densePolyline"] = {"profile":"dense-polyline-v1","maxRows":500000,"maxInputBytes":8388608}
            caps["vertexScalar"] = {"bands":16,"maxRows":16384,"maxPolygons":131072,
                                    "minSizePt":[240,144],"equalAspectForSameUnits":True}
        if mode == "wrong_profile":
            caps["densePolyline"]["profile"] = "other"
        if mode == "wrong_bands":
            caps["vertexScalar"]["bands"] = 8
        if mode == "wrong_scope":
            caps["limits"]["maxRows"] = 500000
        if mode == "wrong_type":
            caps["vertexScalar"]["equalAspectForSameUnits"] = 1
        reply(**caps)
    if h["op"] == "begin":
        f = h["figure"]
        width={"polyline2d":16,"segments2d":32,"triangles2d-scalar":56,"triangles2d-vertex-scalar":72}[f["kind"]]
        reply(nextSeq=0,rowBytes=width,expectedBytes=f["rows"]*width)
    if h["op"] == "chunk":
        assert h["bytes"] % width == 0 and 0 < h["bytes"] <= 262144
        raw.extend(sys.stdin.buffer.read(h["bytes"]))
        reply(nextSeq=h["seq"]+1,receivedBytes=len(raw))
    if h["op"] == "finish":
        assert sha(raw) == f["sha256"]
        if mode=="hang":
            Path(__file__).with_suffix(".started").write_text(str(__import__("os").getpid()))
            time.sleep(60)
        artifact = b'<svg xmlns="http://www.w3.org/2000/svg"/>'
        if mode=="reject":
            print('{"ok":false,"error":{"code":"DEGENERATE","message":"mock"}}', flush=True)
            sys.exit(2)
        if mode=="alter_descriptor":
            f=dict(f,xUnit="m")
        if mode=="drop_profile":
            f.pop("profile",None)
        reply(rows=f["rows"],inputSha256=sha(raw),figure=f,mediaType=media[f["format"]],
              bytes=2**32 if mode=="size" else len(artifact),sha256="0"*64 if mode=="digest" else sha(artifact))
        sys.stdout.buffer.write(artifact if mode!="short" else artifact[:10])
        if mode=="trailing": sys.stdout.buffer.write(b"unexpected bytes")
        sys.stdout.buffer.flush()
        if mode=="short" or mode=="bad_exit": sys.exit(2)
'''

def sha(data):
    return hashlib.sha256(data).hexdigest()

def fixture(root, rows=2, kind="polyline2d", fmt="svg"):
    row = {"polyline2d":(0.,0.), "segments2d":(0.,0.,1.,1.), "triangles2d-scalar":(0.,0.,0.,1.,1.,0.,2.),
           "triangles2d-vertex-scalar":(0.,0.,0.,1.,0.,3.,0.,1.,1.)}[kind]
    data = struct.pack("<" + "d"*len(row), *row) * rows
    if kind == "polyline2d":
        data = data[:-16] + struct.pack("<dd",1.,1.)
    (root/"inputs"/"samples.f64le").write_bytes(data)
    f = {"kind":kind,"rows":rows,"format":fmt,"sizePt":[216,144],"xRange":[0,1],"yRange":[0,1],
         "version":1,"xUnit":"s","yUnit":"V","sha256":sha(data)}
    if kind.startswith("triangles2d-"):
        f.update(valueUnit="K",valueRange=[0,3])
    if kind == "triangles2d-vertex-scalar":
        f.update(sizePt=[360,240],xUnit="mm",yUnit="mm")
    return {"dataRef":"samples","figure":f}

def dense_fixture(root, rows):
    data = b"".join(struct.pack("<dd", i/(rows-1), (i%101)/100) for i in range(rows))
    (root/"inputs"/"dense.f64le").write_bytes(data)
    return {"dataRef":"dense", "figure":{"kind":"polyline2d","rows":rows,"format":"svg",
            "sizePt":[360,240],"xRange":[0,1],"yRange":[0,1],"version":1,"xUnit":"s","yUnit":"V",
            "sha256":sha(data),"profile":"dense-polyline-v1"}}

class Client:
    def __init__(self, root, exe, timeout=5, adapter=ADAPTER, env=None):
        self.proc = subprocess.Popen([sys.executable, "-I", "-B", str(adapter), "--root", str(root), "--mathdraw", str(exe),
                                      "--timeout-seconds", str(timeout)], stdin=-1, stdout=-1, stderr=-1, bufsize=0, env=env)
        self.n = 0
        self.timeout = timeout

    def send(self, method, params, ident=None):
        msg = {"jsonrpc":"2.0","method":method,"params":params}
        if ident is not None:
            msg["id"] = ident
        self.proc.stdin.write(json.dumps(msg).encode() + b"\n")

    def read(self, timeout=None):
        assert select.select([self.proc.stdout],[],[],timeout or self.timeout + 3)[0], "Timed out waiting for MCP reply"
        raw = self.proc.stdout.readline()
        assert raw, self.proc.stderr.read()
        return json.loads(raw)

    def req(self, method, params=None):
        self.n += 1
        self.send(method, params or {}, self.n)
        reply = self.read()
        assert reply["id"] == self.n and reply["jsonrpc"] == "2.0", reply
        return reply

    def init(self):
        msg = self.req("initialize", {"protocolVersion":VERSION, "capabilities":{},
                                       "clientInfo":{"name":"contract-test","version":"1"}})
        assert msg["result"]["protocolVersion"] == VERSION
        self.send("notifications/initialized", {})

    def call(self, tool, args):
        msg = self.req("tools/call", {"name":tool,"arguments":args})
        return msg["result"]["isError"], json.loads(msg["result"]["content"][0]["text"])

    def close(self):
        self.proc.stdin.close()
        try:
            self.proc.wait(timeout=8)
            assert self.proc.returncode == 0, self.proc.stderr.read()
        finally:
            self.proc.kill()
            self.proc.wait()
            self.proc.stdout.close()
            self.proc.stderr.close()

class AdapterTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        (self.root/"inputs").mkdir()
        self.exe = self.root/"fixture-worker"
        self.exe.write_text("#!" + sys.executable + "\n" + MOCK)
        self.exe.chmod(0o700)
        self.mode("good")

    def mode(self, value):
        self.exe.with_suffix(".mode").write_text(value)

    def client(self, *, initialized=True, exe=None, timeout=5):
        c = Client(self.root, exe or self.exe, timeout)
        self.addCleanup(c.close)
        if initialized:
            c.init()
        return c

    def test_lifecycle_and_limits(self):
        c = self.client(initialized=False)
        self.assertIn("error",c.req("tools/list"))
        c.init()
        tools = c.req("tools/list")["result"]["tools"]
        self.assertEqual([t["name"] for t in tools],[CAPS,TOOL,VERIFY])
        self.assertLess(len(json.dumps(tools)),4500)
        self.assertEqual(c.req("tools/call", {"name":"exec","arguments":{}})["error"]["code"],-32602)
        self.assertEqual(c.req("resources/list")["error"]["code"],-32601)
        error, caps = c.call(CAPS,{})
        self.assertFalse(error)
        self.assertEqual(caps["encoding"],"f64le")
        self.assertEqual(caps["rowColumns"]["triangles2d-scalar"][-1],"cellValue")
        self.assertEqual(caps["rowColumns"]["triangles2d-vertex-scalar"],
                         ["x0","y0","v0","x1","y1","v1","x2","y2","v2"])
        self.assertEqual(caps["vertexScalar"],{"bands":16,"maxRows":16384,"maxPolygons":131072,
                                              "minSizePt":[240,144],"equalAspectForSameUnits":True})
        self.assertEqual(caps["densePolyline"],{"profile":"dense-polyline-v1","maxRows":500000,"maxInputBytes":8388608})
        self.assertEqual(caps["limits"]["maxRows"],100000)
        self.assertEqual(caps["limits"]["maxInputBytes"],4194304)

    def test_multichunk_refs_are_fresh_and_scoped(self):
        c = self.client()
        args = fixture(self.root,5000,"triangles2d-scalar")
        err,r = c.call(TOOL,args)
        self.assertFalse(err,r)
        self.assertEqual(r["inputSha256"],args["figure"]["sha256"])
        self.assertFalse(r["mathCorrectnessVerified"])
        self.assertEqual(r["sha256"],sha((self.root/r["artifactPath"]).read_bytes()))
        self.assertEqual(stat.S_IMODE((self.root/r["artifactPath"]).stat().st_mode),0o400)
        self.assertEqual(json.loads((self.root/r["receiptPath"]).read_text()),r)
        check = {"artifactRef":r["artifactRef"],"sha256":r["sha256"]}
        self.assertEqual(c.call(VERIFY,check)[1]["status"],"BYTE_IDENTITY_VERIFIED")
        self.assertEqual(self.client().call(VERIFY,check)[1]["code"],"UNKNOWN_REF")
        self.assertNotEqual(c.call(TOOL,args)[1]["artifactRef"],r["artifactRef"])
        self.assertEqual(c.call(VERIFY,dict(check,sha256="1"*64))[1]["code"],"ARTIFACT_HASH_MISMATCH")
        artifact = self.root/r["artifactPath"]
        artifact.chmod(0o600)
        artifact.write_bytes(b"x"*artifact.stat().st_size)
        self.assertEqual(c.call(VERIFY,check)[1]["code"],"ARTIFACT_HASH_MISMATCH")

    def test_files_and_descriptor_fail_closed(self):
        c = self.client()
        args = fixture(self.root)
        for bad in ("../foo","/etc/hosts","a/b","xx.f64le","",42):
            self.assertTrue(c.call(TOOL,dict(args,dataRef=bad))[0])
        for bad in ({"rows":True},{"version":True},{"kind":"triangles2d-nodal"},{"xUnit":"evil\n"},
                    {"yRange":[5,5]},{"valueUnit":"V"},{"sha256":"invalid"},{"rows":100001}):
            self.assertTrue(c.call(TOOL,dict(args,figure=dict(args["figure"],**bad)))[0],bad)
        src = self.root/"inputs"/"samples.f64le"
        (src.parent/"link.f64le").symlink_to(src)
        self.assertTrue(c.call(TOOL,dict(args,dataRef="link"))[0])
        os.link(src,src.parent/"alias.f64le")
        self.assertTrue(c.call(TOOL,args)[0])
        (src.parent/"alias.f64le").unlink()
        os.mkfifo(src.parent/"fifo.f64le")
        self.assertTrue(c.call(TOOL,dict(args,dataRef="fifo"))[0])
        src.write_bytes(b"0"*32)
        self.assertEqual(c.call(TOOL,args)[1]["code"],"INPUT_HASH_MISMATCH")

    def test_changed_receipt_rejected_even_when_figure_is_unchanged(self):
        c = self.client()
        err,r = c.call(TOOL,fixture(self.root))
        self.assertFalse(err)
        manifest = self.root/r["receiptPath"]
        manifest.chmod(0o600)
        encoded = manifest.read_bytes()
        manifest.write_bytes(encoded.replace(b'"s"', b'"m"'))
        err, failed = c.call(VERIFY,{"artifactRef":r["artifactRef"], "sha256":r["sha256"]})
        self.assertTrue(err)
        self.assertEqual(failed["code"],"STALE_RECEIPT")

    def test_bad_worker_responses_leave_no_publications(self):
        c = self.client()
        args = fixture(self.root)
        for mode in ("old","legacy","wrong_profile","wrong_bands","wrong_scope","wrong_type",
                     "alter_descriptor","size","digest","short","trailing","bad_exit","reject"):
            self.mode(mode)
            err,r = c.call(TOOL,args)
            self.assertTrue(err,(mode,r))
        self.assertEqual(list(self.root.glob("mcp-*/*")),[])

    def expect_invalid(self, c, args, **updates):
        failed = dict(args,figure=dict(args["figure"],**updates))
        err, result = c.call(TOOL,failed)
        self.assertTrue(err,result)
        self.assertEqual(result["code"],"INVALID_ARGUMENTS")

    def test_nodal_semantics_limits_and_chunk_alignment(self):
        c = self.client()
        args = fixture(self.root,4000,"triangles2d-vertex-scalar")
        self.expect_invalid(c,args,rows=16385)
        self.expect_invalid(c,args,profile="dense-polyline-v1")
        self.expect_invalid(c,args,sizePt=[239,144])
        self.expect_invalid(c,args,valueRange=[3,0])
        missing = dict(args,figure={k:v for k,v in args["figure"].items() if k!="valueUnit"})
        self.assertTrue(c.call(TOOL,missing)[0])
        err,r = c.call(TOOL,args)
        self.assertFalse(err,r)
        self.assertEqual(r["figure"],args["figure"])
        self.assertEqual(r["vertexScalarDisplay"]["association"],"vertex")
        self.assertIn("16 explicit scalar bands",r["vertexScalarDisplay"]["display"])
        self.assertFalse(r["mathCorrectnessVerified"])

    def test_dense_explicit_opt_in_and_maximum_size(self):
        c = self.client()
        args = dense_fixture(self.root,500000)
        self.expect_invalid(c,args,rows=500001)
        self.expect_invalid(c,args,profile="implicit")
        self.expect_invalid(c,args,profile=None)
        without_profile = dict(args,figure={k:v for k,v in args["figure"].items() if k!="profile"})
        self.assertEqual(c.call(TOOL,without_profile)[1]["code"],"INVALID_ARGUMENTS")
        self.mode("drop_profile")
        self.assertTrue(c.call(TOOL,args)[0])
        self.assertEqual(list(self.root.glob("mcp-*/*")),[])
        self.mode("good")
        self.assertEqual((self.root/"inputs/dense.f64le").stat().st_size,8000000)
        err,r = c.call(TOOL,args)
        self.assertFalse(err,r)
        self.assertEqual(r["figure"],args["figure"])

    def test_reject_legacy_or_mismatched_caps_in_discovery(self):
        c = self.client()
        for kind in ("legacy","wrong_profile","wrong_bands","wrong_scope","wrong_type"):
            self.mode(kind)
            err,r = c.call(CAPS,{})
            self.assertTrue(err,r)
            self.assertEqual(r["code"],"WORKER_PROTOCOL")

    def wait_started(self):
        marker = self.exe.with_suffix(".started")
        until = time.monotonic() + 4
        while not marker.exists() and time.monotonic() < until:
            time.sleep(0.01)
        return int(marker.read_text())

    def test_busy_cancel_no_reply_or_artifact_then_reuse(self):
        c = self.client(timeout=10)
        self.mode("hang")
        args = fixture(self.root)
        c.send("tools/call",{"name":TOOL,"arguments":args},"cancel-me")
        pid = self.wait_started()
        self.assertEqual(c.call(CAPS,{})[1]["code"],"BUSY")
        c.send("notifications/cancelled",{"requestId":"cancel-me"})
        until = time.monotonic() + 3
        while time.monotonic() < until:
            try: os.kill(pid,0)
            except ProcessLookupError: break
            time.sleep(.01)
        with self.assertRaises(ProcessLookupError):
            os.kill(pid,0)
        self.assertEqual(list(self.root.glob("mcp-*/*")),[])
        self.mode("good")
        self.assertFalse(c.call(TOOL,args)[0])

    def test_timeout_is_bounded(self):
        c = self.client(timeout=1)
        self.mode("hang")
        err,r = c.call(TOOL,fixture(self.root))
        self.assertTrue(err)
        self.assertEqual(r["code"],"DEADLINE")
        self.assertEqual(list(self.root.glob("mcp-*/*")),[])

    def test_invalid_json_can_recover_oversized_line_disconnects(self):
        c = self.client()
        c.proc.stdin.write(b'{"a":1,"a":2}\n')
        self.assertEqual(c.read()["error"]["code"],-32700)
        self.assertEqual(c.req("ping")["result"],{})
        c.proc.stdin.write(b" "*35000 + b"\n")
        self.assertEqual(c.proc.wait(timeout=4),0)

    @unittest.skipUnless(NATIVE, "set MATHDRAW_TEST_BIN to the new native mathdraw")
    def test_real_renderer_eight_paths(self):
        c = self.client(exe=os.path.abspath(NATIVE))
        for kind in ("polyline2d","segments2d","triangles2d-scalar","triangles2d-vertex-scalar"):
            for fmt in ("svg","pdf"):
                args = fixture(self.root,2,kind,fmt)
                err,r = c.call(TOOL,args)
                self.assertFalse(err,r)
                self.assertEqual(r["figure"],args["figure"])
                path = self.root/r["artifactPath"]
                self.assertEqual(sha(path.read_bytes()),r["sha256"])
                if fmt == "svg":
                    self.assertEqual(ET.parse(path).getroot().tag,"{http://www.w3.org/2000/svg}svg")
                else:
                    self.assertTrue(path.read_bytes().startswith(b"%PDF-"))
                    if shutil.which("pdfinfo"):
                        subprocess.run(["pdfinfo",str(path)],stdout=-1,stderr=-1,check=True)
                self.assertFalse(c.call(VERIFY,{"artifactRef":r["artifactRef"],"sha256":r["sha256"]})[0])

    @unittest.skipUnless(NATIVE, "set MATHDRAW_TEST_BIN to the new native mathdraw")
    def test_real_dense_polyline_explicit_and_bad_nodal_data(self):
        c = self.client(exe=os.path.abspath(NATIVE),timeout=30)
        args = dense_fixture(self.root,100001)
        without_profile = dict(args,figure={k:v for k,v in args["figure"].items() if k!="profile"})
        self.assertEqual(c.call(TOOL,without_profile)[1]["code"],"INVALID_ARGUMENTS")
        err,r = c.call(TOOL,args)
        self.assertFalse(err,r)
        self.assertEqual(r["figure"],args["figure"])
        self.assertEqual(r["inputSha256"],args["figure"]["sha256"])
        data = (self.root/r["artifactPath"]).read_bytes()
        self.assertEqual(sha(data),r["sha256"])
        self.assertEqual(ET.fromstring(data).tag,"{http://www.w3.org/2000/svg}svg")
        self.assertFalse(c.call(VERIFY,{"artifactRef":r["artifactRef"],"sha256":r["sha256"]})[0])
        nodal = fixture(self.root,1,"triangles2d-vertex-scalar")
        path = self.root/"inputs/samples.f64le"
        payload = bytearray(path.read_bytes())
        struct.pack_into("<d",payload,2*8,float("nan"))
        path.write_bytes(payload)
        nodal["figure"]["sha256"] = sha(payload)
        err,r = c.call(TOOL,nodal)
        self.assertTrue(err,r)
        self.assertEqual(r["code"],"WORKER_NONFINITE")

if __name__ == "__main__":
    unittest.main()
