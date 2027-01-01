"use strict";

// Run the player embedded in the actual wrapper. Only DOM, Canvas and bitmap decoding are doubles.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const html = fs.readFileSync(process.argv[2] || 0, "utf8");
const [, payload, player] = html.match(/<script id="mdva-data" [^>]+>([\s\S]*?)<\/script>\s*<script>([\s\S]*?)<\/script>/);

async function boot(mode) {
  const draws = [], created = [], controls = {};
  let ticks = 0, bootPlayer;
  const ctx = {
    setTransform() {}, clearRect() {}, fillRect() {}, save() {}, restore() {}, transform() {},
    setLineDash() {}, stroke() {}, beginPath() {}, moveTo() {}, lineTo() {}, closePath() {}, clip() {}, fill() {},
    drawImage: image => draws.push(image.id),
  };
  const document = {
    readyState: "loading",
    addEventListener(type, fn) { assert.equal(type, "DOMContentLoaded"); bootPlayer = fn; },
    getElementById(id) {
      return controls[id] ??= {textContent: "", addEventListener() {},
        getContext: () => ctx, getBoundingClientRect: () => ({width: 64, height: 48})};
    },
  };
  document.getElementById("mdva-data").textContent = payload;
  const scope = {document, window: {addEventListener() {}}, Blob, requestAnimationFrame() { ticks++; }};
  if (mode !== "missing") scope.createImageBitmap = async (blob) => {
    const data = Buffer.from(await blob.arrayBuffer());
    assert.equal(blob.type, "image/png");
    assert.equal(data.subarray(0, 8).toString("hex"), "89504e470d0a1a0a");
    const id = created.length;
    if (mode === "reject" && id === 1) throw new Error("fixture PNG rejection");
    const bitmap = {id, width: data.readUInt32BE(16), height: data.readUInt32BE(20),
      close() { this.closed = true; }};
    if (mode === "dimension" && id === 1) bitmap.width++;
    created.push(bitmap);
    return bitmap;
  };
  vm.runInNewContext(player, scope);
  await bootPlayer();
  return {text: controls["mdva-status"].textContent, draws, ticks, created, controls};
}

async function main() {
  const good = await boot("good");
  assert.match(good.text, /MDVA v1\.1/);
  assert.equal(good.ticks, 1);
  assert.deepEqual(good.draws, [0, 1]);
  for (const mode of ["reject", "dimension", "missing"]) {
    const r = await boot(mode);
    assert.match(r.text, new RegExp("Incomplete.*raster " + (mode === "missing" ? 0 : 1), "i"));
    assert.equal(r.ticks, 0);
    assert.deepEqual(r.draws, []);
    assert.ok(r.created.every(b => b.closed));
    assert.ok(r.controls["mdva-play"].disabled);
  }
}
main().catch(err => {console.error(err); process.exitCode = 1;});
