"""Compare LabSpec's four projected-ink frames in PDF, SVG and the offline player."""

import argparse
import io
import json
from pathlib import Path
import re
import subprocess
import tempfile

from PIL import Image

# Coordinates are in page points, counted down from the top left.
PROBES = {
    "cross": (24, 32), "horizontal": (49, 32), "island": (120, 40),
    "hole": (32, 56), "one-direction": (48, 38), "gap": (111, 52),
    "light": (72, 50), "white": (153, 60),
}


def check(values, name):
    for key, level in values.items():
        if key in ("cross", "horizontal", "island"):
            if not 122 <= level <= 158:
                raise ValueError(f"{name}: expected ink at half opacity, {key}={level}")
        elif level < 245:
            raise ValueError(f"{name}: stray ink, {key}={level}")
    print(name, values)


def static_files(folder):
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp) / "ink"
        subprocess.run(["pdftoppm", "-r", "576", "-singlefile", str(folder / "ink.pdf"), str(base)], check=True)
        pdf = Image.open(base.with_suffix(".ppm")).convert("RGB")
        check({k: pdf.getpixel((x*8, y*8))[0] for k, (x, y) in PROBES.items()}, "PDF")
        for i in range(4):
            data = subprocess.check_output(["rsvg-convert", "-w", "1504", str(folder / f"ink{i}.svg")])
            image = Image.open(io.BytesIO(data)).convert("RGB")
            if image.size != pdf.size:
                raise ValueError("viewport mismatch")
            check({k: image.getpixel((x*8, y*8))[0] for k, (x, y) in PROBES.items()}, f"SVG {i}")


def browser(folder, chrome):
    # Drive the shipped UI. Never replace the player or its decoder.
    audit = """
<script>
window.addEventListener('load', async () => {
  const wait = () => new Promise(resolve => setTimeout(resolve, 120));
  const canvas = document.getElementById("mdva-canvas");
  const scrub = document.getElementById("mdva-scrubber");
  const frames = [];
  await wait();
  for (const i of [0, 1, 2, 3]) {
    scrub.value = i;
    scrub.dispatchEvent(new Event("input"));
    await wait();
    const label = document.getElementById("mdva-frame-label").textContent;
    if (!label.startsWith((i+1) + " / 4 (paused")) throw new Error(label);
    const scale = .96 * Math.min(canvas.width / 188, canvas.height / 140);
    const ctx = canvas.getContext("2d");
    const values = {};
    for (const [key,[x,y]] of Object.entries(PROBES)) {
      const u = Math.floor(canvas.width/2 + (x-94)*scale);
      const v = Math.floor(canvas.height/2 + (y-70)*scale);
      values[key] = ctx.getImageData(u, v, 1, 1).data[0];
    }
    frames.push(values);
  }
  document.body.innerHTML = '<pre>' + JSON.stringify(frames) + '</pre>';
});
</script>"""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "player.html"
        path.write_text((folder / "ink.html").read_text() + audit.replace("PROBES", json.dumps(PROBES)))
        data = subprocess.check_output([
            chrome, "--headless", "--disable-gpu", "--no-first-run", "--window-size=1900,1400",
            f"--user-data-dir={tmp}/profile", "--virtual-time-budget=1800", "--dump-dom", path.as_uri(),
        ], text=True, timeout=60)
    match = re.search("<pre>(.+?)</pre>", data)
    if not match:
        raise RuntimeError("The four frames did not finish loading")
    for i, values in enumerate(json.loads(match[1])):
        check(values, f"Canvas {i}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="MATHDRAW_LAB_ARTIFACTS used by LabSpec")
    parser.add_argument("--chrome", default="google-chrome")
    args = parser.parse_args()
    static_files(args.folder)
    browser(args.folder, args.chrome)


if __name__ == "__main__":
    main()
