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

async function check(path, mugEffects) {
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
  for (let i = 0; i < doc.footer.frameCount; i++) {
    const frame = await doc.decodeFrame(i);
    if (frame.frameIdx !== i || !frame.ops.length) throw new Error("Invalid frame " + i);
    if (mugEffects) checkMugEffects(frame);
  }
  console.log(path, doc.footer.frameCount, "frames decoded, embedded data identical");
}

async function main() {
  const args = process.argv.slice(2);
  const mugEffects = args[0] === "--mug-effects";
  if (mugEffects) args.shift();
  if (!args.length) throw new Error("Expected at least one MDVA file");
  for (const path of args) await check(path, mugEffects);
}

main().catch(error => { console.error(error); process.exitCode = 1; });
