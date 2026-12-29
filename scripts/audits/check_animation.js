"use strict";

// Use the shipped player decoder, without a browser or a raster comparison.
const { readFileSync } = require("node:fs");
const { MdvaDocument, decodeBase122 } = require("../../crates/mathdraw-export/src/html_anim/player.js");

const player = readFileSync(require.resolve("../../crates/mathdraw-export/src/html_anim/player.js"), "utf8");

function checkMugEffects({ frameIdx, ops }) {
  const groups = ops.filter(o => o.op === 0x03 && o.opacity === Math.round(255 * 0.52));
  const fills = ops.filter(o => o.op === 0x20);
  const shadows = fills.filter(o => o.css.startsWith("rgba("));
  const pens = new Set(ops.filter(o => o.op === 0x21).map(o => o.styleId));
  if (groups.length !== 2 || shadows.length !== 2 || fills.length !== 1 + 2 + 2 * 16 ||
      pens.size !== 3 || ops.some(o => o.op === 0x30)) {
    throw new Error("Expected two transparent 16-band sheets, shadows, UV pens and outline at frame " + frameIdx);
  }
}

// The fixture combines a semitransparent ramp, a hole and an island,
// followed by a dashed two-pass line and the three glyphs of "Ink".
function checkInk(doc, frames) {
  if (frames.length !== 4) throw new Error("Expected four ink frames");
  const order = frames.map(frame => {
    let layer = 0, depth = 0;
    const paint = [];
    for (const op of frame.ops) {
      if (op.op === 1) depth++;
      if (op.op === 2) depth--;
      if (op.op === 3) {
        if (op.opacity !== 128 || layer) throw new Error("Expected one half-opacity group");
        layer++;
      }
      if (op.op === 4) layer--;
      if (op.op === 0x20 && depth) {
        if (Math.min(...op.path.xs) < 137 || layer) throw new Error("Misplaced glyph");
        paint.push("glyph");
      }
      if (op.op !== 0x21 || !depth) continue;
      const pen = doc.styles[op.styleId];
      if (op.dashOffsetPt !== 0) throw new Error("Wrong phase on first segment");
      if (layer) {
        if (depth !== 2 || pen.widthPt !== 1.25) throw new Error("Unclipped hatch");
        paint.push(Math.max(...op.path.xs) > 100 ? "cross" : "single");
      } else {
        if (pen.dashesPt.join() !== "8,4") throw new Error("Lost dash style");
        paint.push("line");
      }
    }
    return paint.join();
  });
  if (!order.every(s => s === "cross,single,line,line,glyph,glyph,glyph")) throw new Error(order.join("\n"));
  const decoded = frames.map(f => JSON.stringify(f.ops));
  if (decoded[0] !== decoded[3] || new Set(decoded).size !== 3) throw new Error("Wrong seed or playback order");
}

async function check(path, mode) {
  const source = readFileSync(path);
  const html = readFileSync(path.replace(/\.mdva$/, ".html"), "utf8");
  const tag = '<script id="mdva-data" type="application/x-mdva-base122">';
  const begin = html.indexOf(tag);
  const end = html.indexOf("</script>", begin);
  if (begin < 0 || end < 0 || !source.equals(decodeBase122(html.slice(begin + tag.length, end)))) {
    throw new Error("HTML payload differs from " + path);
  }
  if (!html.includes("<script>\n" + player + "\n</script>")) throw new Error("Different player in " + path);
  const doc = new MdvaDocument(new Uint8Array(source));
  const ink = [];
  for (let i = 0; i < doc.footer.frameCount; i++) {
    const frame = await doc.decodeFrame(i);
    if (frame.frameIdx !== i || !frame.ops.length) throw new Error("Invalid frame " + i);
    if (mode === "--mug-effects") checkMugEffects(frame);
    if (mode === "--projected-ink") ink.push(frame);
  }
  if (mode === "--projected-ink") checkInk(doc, ink);
  console.log(path, doc.footer.frameCount, "frames decoded, embedded data identical");
}

async function main() {
  const args = process.argv.slice(2);
  const mode = ["--mug-effects", "--projected-ink"].includes(args[0]) ? args.shift() : null;
  if (!args.length) throw new Error("Expected at least one MDVA file");
  for (const path of args) await check(path, mode);
}

main().catch(error => { console.error(error); process.exitCode = 1; });
