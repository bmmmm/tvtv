// SPDX-License-Identifier: GPL-3.0-or-later
// Smoke test for the WebAssembly build: loads bc101.js under Node, plays one second of every
// scene after one warm-up frame and fails if a scene draws nothing or a frame takes longer than
// the Pi's 20 ms budget (which on a workstation means something is badly wrong). Also fails if a
// scene defined in src/scenes/ is not registered; standby, the social channels and teletext stay off the web.
// With a teletext snapshot as second argument, teletext is timed too and has to draw another
// picture with it than without (make check-sim SNAPSHOT=...).
// Timed in CPU time of this thread, so that a busy machine does not fail a scene; node before 23.9
// has only the wall clock.
//   node web/check.js build/site/bc101.js [show.bin]
const fs = require("fs"), path = require("path");
const now = process.threadCpuUsage
  ? () => { const u = process.threadCpuUsage(); return (u.user + u.system) / 1e3; }
  : () => Number(process.hrtime.bigint()) / 1e6;
const createBC101 = require(path.resolve(process.argv[2]));
const OFF_WEB = ["black", "pixel", "dem0", "text", "teletext"];
const snapshot = process.argv[3] && fs.readFileSync(process.argv[3]);
const dir = path.join(__dirname, "..", "src", "scenes");
const defined = fs.readdirSync(dir).filter(f => f.endsWith(".c")).flatMap(f =>
  [...fs.readFileSync(path.join(dir, f), "utf8").matchAll(/^const Scene scene_\w+\s*=\s*\{\s*"([^"]+)"/gm)].map(x => x[1]));
if (!defined.length) throw new Error("no scene definitions found in " + dir);
createBC101().then(async first => {
  const name = first.cwrap("web_scene_name", "string", ["number"]), W = first._web_w(), H = first._web_h();
  const count = first._web_scene_count();
  let bad = 0;
  const registered = new Set(Array.from({ length: count }, (_, i) => name(i)));
  for (const n of defined)
    if (!OFF_WEB.includes(n) && !registered.has(n)) { bad++; console.log(`FAIL ${n.padEnd(9)} defined but not registered`); }
  for (let i = 0; i < count; i++) {
    // a fresh module each: the last scene's picture would pass for one that draws nothing
    const m = await createBC101();
    const start = m.cwrap("web_start", null, ["number", "number"]), step = m.cwrap("web_step", "number", ["number"]);
    if (m._web_init() !== 0) throw new Error("fonts did not load");
    start(i, 1);
    step(0.02); // the first frame also pays for the JIT (36 ms on a cold runner): drawn, not timed
    let p = 0, worst = 0;
    for (let k = 0; k < 50; k++) {
      const t0 = now();
      p = step(0.02);
      worst = Math.max(worst, now() - t0);
    }
    const px = m.HEAPU8.subarray(p, p + W * H * 4);
    let lit = 0;
    for (let j = 0; j < px.length; j += 4) if (px[j] | px[j + 1] | px[j + 2]) lit++;
    const ok = lit > 0 && worst < 20;
    if (!ok) bad++;
    console.log(`${ok ? "ok  " : "FAIL"} ${name(i).padEnd(9)} worst ${worst.toFixed(2).padStart(6)} ms  ${String(Math.round(100 * lit / (W * H))).padStart(3)} % lit`);
  }
  if (snapshot) {
    // 4 s each, well past the counter in the header: a page without the file is KEIN EMPFANG
    const draw = async bytes => {
      const m = await createBC101();
      if (m._web_init() !== 0) throw new Error("fonts did not load");
      if (bytes) {
        const n = Math.min(bytes.length, 185925);
        m.HEAPU8.set(bytes.subarray(0, n), m._web_snapshot_buf());
        const why = m.cwrap("web_snapshot", "string", ["number"])(n);
        if (why) throw new Error("snapshot turned down: " + why);
        if (m._web_scene_count() !== count + 1) throw new Error("teletext is not offered with a snapshot");
      }
      m._web_start(count, 1);
      let p = m._web_step(0.02), worst = 0;
      for (let k = 0; k < 200; k++) {
        const t0 = now();
        p = m._web_step(0.02);
        worst = Math.max(worst, now() - t0);
      }
      return { px: Buffer.from(m.HEAPU8.slice(p, p + W * H * 4)), worst };
    };
    const without = await draw(null), with_ = await draw(snapshot);
    let lit = 0;
    for (let j = 0; j < with_.px.length; j += 4) if (with_.px[j] | with_.px[j + 1] | with_.px[j + 2]) lit++;
    const ok = lit > 0 && !with_.px.equals(without.px) && with_.worst < 20;
    if (!ok) bad++;
    console.log(`${ok ? "ok  " : "FAIL"} teletext  worst ${with_.worst.toFixed(2).padStart(6)} ms  ${String(Math.round(100 * lit / (W * H))).padStart(3)} % lit, ${with_.px.equals(without.px) ? "same picture as without" : "differs from"} the snapshot-less one`);
  } else console.log("skip teletext  no snapshot given");
  process.exit(bad ? 1 : 0);
});
