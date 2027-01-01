"""Per-owner POSIX directory capabilities. Do not accept paths from MCP callers."""
import hashlib
import os
import secrets
import stat
from contextlib import contextmanager

from contract import ART, HEX, SESSION_BYTES, SESSION_FILES, NODAL, NODAL_DISPLAY, encode, keys, matches, require

DIR = os.O_RDONLY | os.O_CLOEXEC | os.O_DIRECTORY | os.O_NOFOLLOW
READ = os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NONBLOCK

@contextmanager
def fdopen(name, flags, parent):
    fd = os.open(name, flags, dir_fd=parent)
    try:
        yield fd
    finally:
        os.close(fd)

def file_stamp(st):
    return (st.st_dev, st.st_ino, st.st_size, st.st_ctime_ns, st.st_mtime_ns, st.st_nlink)

def frozen_read(parent, name, expected_size):
    with fdopen(name, READ, parent) as fd:
        st = os.fstat(fd)
        require(stat.S_ISREG(st.st_mode) and st.st_nlink == 1 and st.st_size == expected_size,
                "FILE_TYPE_OR_SIZE", "Expected one regular file of the declared length.")
        data = bytearray()
        while len(data) < expected_size:
            part = os.read(fd, min(expected_size - len(data), 131072))
            require(part, "STALE_FILE", "File changed while reading.")
            data.extend(part)
        require(not os.read(fd, 1) and file_stamp(os.fstat(fd)) == file_stamp(st),
                "STALE_FILE", "File changed while reading.")
        return data

def digest(data):
    return hashlib.sha256(data).hexdigest()

def put_new(parent, name, data):
    fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_CLOEXEC | os.O_NOFOLLOW, 0o400, dir_fd=parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
    except BaseException:
        os.unlink(name, dir_fd=parent)
        raise

class Store:
    def __init__(self, root):
        require(os.path.isabs(root), "CONFIG", "An absolute private job directory is required.")
        self.root = os.open(root, DIR)
        st = os.fstat(self.root)
        require(st.st_uid == os.geteuid() and st.st_mode & 0o077 == 0,
                "CONFIG", "Job directory must be owned by the server user with mode 0700.")
        self.inputs = os.open("inputs", DIR, dir_fd=self.root)
        st = os.fstat(self.inputs)
        require(st.st_uid == os.geteuid() and st.st_mode & 0o022 == 0, "CONFIG", "inputs must not be writable by others.")
        self.session = "mcp-" + secrets.token_hex(16)
        os.mkdir(self.session, mode=0o700, dir_fd=self.root)
        self.out = os.open(self.session, DIR, dir_fd=self.root)
        self.records = {}
        self.used = 0

    def input(self, ref, expected_size, expected_hash):
        data = frozen_read(self.inputs, ref + ".f64le", expected_size)
        require(digest(data) == expected_hash, "INPUT_HASH_MISMATCH", "Staged bytes do not match the pinned input digest.")
        return data

    def capacity(self, size):
        require(len(self.records) < SESSION_FILES and self.used + size <= SESSION_BYTES,
                "QUOTA", "This session's artifact count or byte limit would be exceeded.")

    def publish(self, figure, data):
        self.capacity(len(data))
        ref = secrets.token_hex(16)
        ext = figure["format"]
        artifact, manifest = f"{ref}.{ext}", f"{ref}.json"
        receipt = {"artifactRef": ref, "artifactPath": f"{self.session}/{artifact}",
                   "receiptPath": f"{self.session}/{manifest}", "sha256": digest(data),
                   "bytes": len(data), "mediaType": {"svg":"image/svg+xml", "pdf":"application/pdf"}[ext],
                   "inputSha256": figure["sha256"], "figure": figure, "mathCorrectnessVerified": False,
                   "visualQualityVerified": False}
        if figure["kind"] == NODAL:
            receipt["vertexScalarDisplay"] = NODAL_DISPLAY
        # Stage under an unguessable name, then link without replacement. Publish the receipt last.
        self._publish_file(artifact, data)
        try:
            self._publish_file(manifest, encode(receipt) + b"\n")
        except BaseException:
            os.unlink(artifact, dir_fd=self.out)
            raise
        self.records[ref] = receipt
        self.used += len(data)
        return receipt

    def _publish_file(self, name, data):
        tmp = ".stage-" + secrets.token_hex(16)
        put_new(self.out, tmp, data)
        try:
            os.link(tmp, name, src_dir_fd=self.out, dst_dir_fd=self.out, follow_symlinks=False)
        finally:
            os.unlink(tmp, dir_fd=self.out)

    def verify(self, args):
        require(keys(args, ["artifactRef", "sha256"]) and matches(args["artifactRef"], ART) and matches(args["sha256"], HEX))
        ref = args["artifactRef"]
        require(ref in self.records, "UNKNOWN_REF", "Artifact handle is not from this session.")
        receipt = self.records[ref]
        require(receipt["sha256"] == args["sha256"], "ARTIFACT_HASH_MISMATCH", "Expected digest differs from original receipt.")
        encoded = encode(receipt) + b"\n"
        require(frozen_read(self.out, ref + ".json", len(encoded)) == encoded, "STALE_RECEIPT", "Saved receipt has changed.")
        data = frozen_read(self.out, ref + "." + receipt["figure"]["format"], receipt["bytes"])
        require(digest(data) == args["sha256"], "ARTIFACT_HASH_MISMATCH", "Artifact bytes differ from expected digest.")
        return {"status": "BYTE_IDENTITY_VERIFIED", "artifactRef":ref, "sha256":args["sha256"], "bytes":len(data),
                "structureVerified":False, "mathCorrectnessVerified":False, "visualQualityVerified":False}

    def close(self):
        for fd in (self.out, self.inputs, self.root):
            os.close(fd)
