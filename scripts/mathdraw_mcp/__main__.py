"""Minimal tools-only Model Context Protocol server on local POSIX stdio."""
import argparse
import asyncio
import os
import stat
import sys

from contract import LINE, MCP, SESSION_BYTES, SESSION_FILES, TOOLS, Failure, encode, keys, parse, require, validate
from store import Store
from worker import capabilities, render

def result(value, error=False):
    return {"content":[{"type":"text", "text":encode(value).decode("ascii")}], "isError":error}

def rpc_error(code, message):
    return {"error":{"code":code, "message":message}}

def valid_id(value):
    return (type(value) is int and -(2**53 - 1) <= value <= 2**53 - 1) or (isinstance(value, str) and len(value) <= 128)

class Server:
    def __init__(self, store, exe, timeout, writer):
        self.store, self.exe, self.timeout, self.writer = store, exe, timeout, writer
        self.state = "new"
        self.task, self.request_id = None, None

    async def send(self, ident, reply):
        self.writer.write(encode({"jsonrpc":"2.0", "id":ident, **reply}) + b"\n")
        await asyncio.wait_for(self.writer.drain(), 5)

    async def execute(self, name, args):
        if name == "mathdraw_artifact_verify":
            return self.store.verify(args)
        if name == "mathdraw_capabilities":
            require(keys(args, []))
            return await capabilities(self.exe) | {"maxSessionArtifacts":SESSION_FILES, "maxSessionArtifactBytes":SESSION_BYTES}
        figure, width = validate(args)
        self.store.capacity(1)
        data = self.store.input(args["dataRef"], figure["rows"] * width, figure["sha256"])
        artifact = await render(self.exe, figure, width, data)
        return self.store.publish(figure, artifact)

    async def call(self, ident, name, args):
        try:
            async with asyncio.timeout(self.timeout):
                payload = result(await self.execute(name, args))
        except Failure as exc:
            payload = result({"code":exc.code, "message":exc.message}, True)
        except TimeoutError:
            payload = result({"code":"DEADLINE", "message":"Tool deadline exceeded."}, True)
        except (OSError, asyncio.IncompleteReadError):
            payload = result({"code":"LOCAL_IO", "message":"Staged file or worker I/O unavailable."}, True)
        await self.send(ident, {"result":payload})

    def notification(self, method, params):
        if method == "notifications/initialized" and self.state == "negotiated":
            self.state = "ready"
        if method != "notifications/cancelled" or not self.task or self.task.done():
            return
        target = params.get("requestId")
        if valid_id(target) and target == self.request_id and not self.task.cancelling():
            self.task.cancel()

    def initialize(self, params):
        info = params.get("clientInfo")
        if self.state != "new":
            return rpc_error(-32600, "Already initialized.")
        if not (isinstance(params.get("protocolVersion"), str) and isinstance(params.get("capabilities"), dict)
                and isinstance(info, dict) and isinstance(info.get("name"), str) and isinstance(info.get("version"), str)):
            return rpc_error(-32602, "Invalid initialization parameters.")
        self.state = "negotiated"
        return {"result":{"protocolVersion":MCP, "capabilities":{"tools":{}},
                          "serverInfo":{"name":"mathdraw-figures", "version":"1.0.0"}}}

    def request(self, ident, method, params):
        if self.task and not self.task.done() and ident == self.request_id:
            return rpc_error(-32600, "Request ID already in use.")
        if method == "ping":
            return {"result":{}}
        if method == "initialize":
            return self.initialize(params)
        if self.state != "ready":
            return rpc_error(-32002, "Initialize and send notifications/initialized first.")
        if method == "tools/list":
            return {"result":{"tools":TOOLS}} if "cursor" not in params else rpc_error(-32602, "Unknown cursor.")
        if method != "tools/call":
            return rpc_error(-32601, "Unknown method.")
        if params.get("name") not in [t["name"] for t in TOOLS] or not isinstance(params.get("arguments", {}), dict):
            return rpc_error(-32602, "Unknown tool or invalid arguments.")
        if self.task and not self.task.done():
            return {"result":result({"code":"BUSY", "message":"One tool call can run at a time."}, True)}
        self.request_id = ident
        self.task = asyncio.create_task(self.call(ident, params["name"], params.get("arguments", {})))
        return None

    async def line(self, data):
        try:
            message = parse(data)
        except (ValueError, RecursionError):
            return await self.send(None, rpc_error(-32700, "Invalid UTF-8 JSON."))
        valid = isinstance(message, dict) and message.get("jsonrpc") == "2.0" and isinstance(message.get("method"), str)
        if not valid:
            return await self.send(None, rpc_error(-32600, "Invalid JSON-RPC request."))
        params = message.get("params", {})
        if "id" not in message:
            if isinstance(params, dict):
                self.notification(message["method"], params)
            return
        ident = message["id"]
        if not valid_id(ident):
            return await self.send(None, rpc_error(-32600, "Invalid request ID."))
        reply = self.request(ident, message["method"], params) if isinstance(params, dict) else rpc_error(-32602, "Expected object params.")
        if reply is not None:
            await self.send(ident, reply)

    async def close(self):
        if not self.task:
            return
        if not self.task.done() and not self.task.cancelling():
            self.task.cancel()
        await asyncio.gather(self.task, return_exceptions=True)

async def serve(store, exe, timeout):
    loop = asyncio.get_running_loop()
    reader = asyncio.StreamReader(limit=LINE)
    rt, _ = await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin.buffer)
    wt, proto = await loop.connect_write_pipe(asyncio.streams.FlowControlMixin, sys.stdout.buffer)
    writer = asyncio.StreamWriter(wt, proto, None, loop)
    server = Server(store, exe, timeout, writer)
    try:
        while True:
            data = await reader.readline()
            if not data or not data.endswith(b"\n") or len(data) > LINE:
                return
            await server.line(data)
    except (ValueError, BrokenPipeError, ConnectionResetError, TimeoutError):
        pass
    finally:
        await server.close()
        rt.close()
        writer.close()

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--root", required=True, help="absolute, private 0700 directory with owner-staged inputs/")
    p.add_argument("--mathdraw", required=True, help="absolute trusted native executable")
    p.add_argument("--timeout-seconds", type=int, default=30, choices=range(1, 121), metavar="1..120")
    args = p.parse_args()
    try:
        require(os.path.isabs(args.mathdraw) and stat.S_ISREG(os.stat(args.mathdraw).st_mode) and os.access(args.mathdraw, os.X_OK),
                "CONFIG", "--mathdraw must name an executable regular file by absolute path.")
        store = Store(args.root)
        try:
            asyncio.run(serve(store, args.mathdraw, args.timeout_seconds))
        finally:
            store.close()
    except (OSError, Failure) as exc:
        print(exc.message if isinstance(exc, Failure) else "Unable to open configured local resources.", file=sys.stderr)
        return 2
    return 0

if __name__ == "__main__":
    sys.exit(main())
