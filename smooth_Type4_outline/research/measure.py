"""Run the reader probe on independent single pages and record PDF stream lengths."""
import argparse
import csv
import hashlib
import json
from pathlib import Path
import subprocess


def stream_lengths(path):
    output = subprocess.check_output(["qpdf", "--json=2", "--json-key=qpdf", path])
    objects = json.loads(output)["qpdf"][1]
    mesh, other = [], []
    for obj in objects.values():
        if "stream" not in obj:
            continue
        info = obj["stream"]["dict"]
        size = info["/Length"]
        if isinstance(size, str):
            size = objects["obj:" + size]["value"]
        target = mesh if info.get("/ShadingType") == 4 else other
        target.append(size)
    return len(mesh), sum(mesh), sum(other)


def inventory(samples, dest):
    with dest.open("w") as out:
        table = csv.writer(out, delimiter="\t", lineterminator="\n")
        table.writerow(["sample", "bytes", "streams4", "mesh_bytes", "other_stream_bytes", "remaining_bytes", "sha256"])
        for key, file in samples:
            content = file.read_bytes()
            count, mesh, other = stream_lengths(file)
            table.writerow([key, len(content), count, mesh, other, len(content) - mesh - other,
                            hashlib.sha256(content).hexdigest()])


def playback(samples, dest, probe, rounds):
    with dest.open("w") as out:
        for i in range(rounds):
            for key, file in (reversed(samples) if i % 2 else samples):
                result = subprocess.check_output([probe, file, "1", "988", "1976"], text=True)
                header, first, second = result.splitlines()
                if not out.tell():
                    print(f"sample\tround\t{header}", file=out)
                print(f"{key}\t{i+1}\t{first}\n{key}\t{i+1}\t{second}", file=out, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--probe", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("samples", nargs="+", metavar="label=file.pdf")
    args = parser.parse_args()
    samples = [(key, Path(name)) for key, name in (s.split("=", 1) for s in args.samples)]
    if args.rounds < 1 or len(dict(samples)) != len(samples):
        parser.error("use a positive round count and distinct labels")
    args.out.mkdir(parents=True, exist_ok=True)
    inventory(samples, args.out / "streams.tsv")
    playback(samples, args.out / "timings.tsv", args.probe, args.rounds)


if __name__ == "__main__":
    main()
