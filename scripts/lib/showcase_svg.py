"""Assemble SVG frames into a SMIL timeline without changing their drawing commands."""

from pathlib import Path
import re
from typing import Sequence
import xml.etree.ElementTree as ET

SVG = "{http://www.w3.org/2000/svg}"
ET.register_namespace("", SVG[1:-1])


def _prefix_ids(frame: ET.Element, prefix: str) -> None:
    for node in frame.iter():
        if "id" in node.attrib:
            node.set("id", prefix + node.get("id"))
        for key, value in node.items():
            if key == "href" and value.startswith("#"):
                node.set(key, "#" + prefix + value[1:])
            elif "url(#" in value:
                node.set(key, re.sub(r"url\(#([^)]+)\)", lambda m: f"url(#{prefix}{m[1]})", value))


def pack_frames_to_smil_svg(
    frame_paths: Sequence[Path],
    out_path: Path,
    fps: float,
    ping_pong: bool = False,
    end_hold: int = 1,
) -> Path:
    """Keep every panel's clip, local paint references, subpath origins and precision."""
    n = len(frame_paths)
    if not n or fps <= 0:
        raise ValueError("Expected at least one frame and a positive frame rate")
    schedule = list(range(n))
    if ping_pong and n > 1:
        hold = max(1, end_hold)
        schedule = [0] * hold + schedule[1:-1] + [n - 1] * hold + schedule[-2:0:-1]

    first = ET.parse(frame_paths[0]).getroot()
    page = ET.Element(SVG + "svg", dict(first.attrib))
    for k, path in enumerate(frame_paths):
        frame = ET.parse(path).getroot() if k else first
        if frame.get("viewBox") != page.get("viewBox"):
            raise ValueError(f"Frame has a different viewport: {path}")
        _prefix_ids(frame, f"f{k}_")
        group = ET.SubElement(page, SVG + "g", id=f"f{k}", display="none" if k else "inline")
        ET.SubElement(
            group, SVG + "animate", attributeName="display",
            values=";".join("inline" if i == k else "none" for i in schedule),
            dur=f"{len(schedule) / fps:.8g}s", calcMode="discrete", repeatCount="indefinite",
        )
        group.extend(frame)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    ET.ElementTree(page).write(out_path, encoding="utf-8")
    return out_path
