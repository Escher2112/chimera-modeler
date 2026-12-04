// Drives the modeler with a real mouse and keyboard in Chrome: click-select, drag-to-move, undo/redo,
// the move and size handles, add/delete by key, save, reload, autosave. Prints ok/FAIL per step.
//   node tests/interact-check.cjs [url] [--shot after-drag.png]
// It saves a scene called zz-test; delete scenes/zz-test.json and its .history copies afterwards.
const { chromium } = require(process.env.PLAYWRIGHT_PATH || "playwright");   // npm i -D playwright, or point PLAYWRIGHT_PATH at a copy
const URL = process.argv.slice(2).find((a) => a.startsWith("http")) || "http://127.0.0.1:8830/";
const shotArg = process.argv.indexOf("--shot");
const SHOT = shotArg > 0 ? process.argv[shotArg + 1] : null;

(async () => {
  const browser = await chromium.launch({ channel: "chrome", headless: true, args: ["--use-angle=metal", "--ignore-gpu-blocklist"] });
  const page = await browser.newPage({ viewport: { width: 1500, height: 900 } });
  const errors = [];
  page.on("pageerror", (e) => errors.push("PAGEERROR " + e.message));
  page.on("console", (m) => { if (m.type() === "error" && !m.text().includes("favicon")) errors.push(m.text()); });
  const out = [];
  const ok = (name, cond, extra = "") => out.push(`${cond ? "ok  " : "FAIL"} ${name}${extra ? "   " + extra : ""}`);
  const ev = (fn, arg) => page.evaluate(fn, arg);
  const head = () => ev(() => window.__chimera.state.doc.parts.find((p) => p.name === "Head"));
  const settle = () => page.waitForTimeout(250);

  await page.goto(URL + "?demo", { waitUntil: "load" });
  await page.waitForFunction(() => window.__chimera);
  await settle();

  // a screen point whose ray really hits the Head (checked with the shader's own pick)
  const spot = await ev(() => {
    const c = window.__chimera, parts = c.state.doc.parts, hi = parts.findIndex((p) => p.name === "Head");
    const r = document.getElementById("view").getBoundingClientRect();
    const v = new c.THREE.Vector3(parts[hi].pos[0], parts[hi].pos[1] + 0.27, parts[hi].pos[2]).project(c.camera);
    const h = c.view.pickNdc(v.x, v.y);
    return { x: r.left + ((v.x + 1) / 2) * r.width, y: r.top + ((1 - v.y) / 2) * r.height, hitIndex: h.index, hi };
  });
  ok("a point on the head picks the head", spot.hitIndex === spot.hi, JSON.stringify(spot));

  // 1. click selects
  await page.mouse.click(spot.x, spot.y);
  await settle();
  const sel = await ev(() => { const s = window.__chimera.state; return s.doc.parts.find((p) => p.id === s.selId)?.name; });
  ok("click selects the head", sel === "Head", "selected " + sel);

  // 2. drag moves it. Deselect first: once a part is selected its handles sit over its middle and take the drag.
  await page.keyboard.press("Escape");
  await settle();
  const before = await head();
  await page.mouse.move(spot.x, spot.y);
  await page.mouse.down();
  for (let i = 1; i <= 12; i++) { await page.mouse.move(spot.x + i * 10, spot.y); await page.waitForTimeout(16); }
  await page.mouse.up();
  await settle();
  const after = await head();
  const moved = Math.hypot(after.pos[0] - before.pos[0], after.pos[1] - before.pos[1], after.pos[2] - before.pos[2]);
  ok("dragging the head moves it", moved > 0.1, `moved ${moved.toFixed(3)}  ${JSON.stringify(before.pos)} -> ${JSON.stringify(after.pos)}`);
  const status = await ev(() => document.getElementById("status").textContent);
  ok("status bar shows a frame rate while moving", /fps/.test(status) || /still frame/.test(status), status);
  if (SHOT) { await page.screenshot({ path: SHOT }); out.push("shot " + SHOT); }

  // 2b. dragging empty space orbits the camera and leaves the parts alone
  const cam0 = await ev(() => window.__chimera.camera.position.toArray());
  const parts0 = await ev(() => JSON.stringify(window.__chimera.state.doc.parts));
  await page.mouse.move(260, 160);
  await page.mouse.down();
  for (let i = 1; i <= 10; i++) { await page.mouse.move(260 + i * 12, 160 + i * 3); await page.waitForTimeout(16); }
  await page.mouse.up();
  await settle();
  const cam1 = await ev(() => window.__chimera.camera.position.toArray());
  ok("dragging empty space orbits", Math.hypot(cam1[0] - cam0[0], cam1[1] - cam0[1], cam1[2] - cam0[2]) > 0.1 &&
    parts0 === (await ev(() => JSON.stringify(window.__chimera.state.doc.parts))));
  await ev(() => { const c = window.__chimera; c.camera.position.set(2.2, 1.7, 2.9); c.orbit.target.set(0, 0.45, 0); c.orbit.update(); });
  await settle();

  // 3. undo / redo
  await page.keyboard.press("Meta+z");
  await settle();
  const undone = await head();
  ok("undo puts it back", JSON.stringify(undone.pos) === JSON.stringify(before.pos), JSON.stringify(undone.pos));
  await page.keyboard.press("Meta+Shift+z");
  await settle();
  const redone = await head();
  ok("redo moves it again", JSON.stringify(redone.pos) === JSON.stringify(after.pos), JSON.stringify(redone.pos));

  // 4. the move handle's X arrow: hover along a line to the right of the part until the handles report axis X
  await ev(() => window.__chimera.select(window.__chimera.state.doc.parts.find((p) => p.name === "Head").id));
  await page.keyboard.press("w");
  await settle();
  const centre = await ev(() => {
    const c = window.__chimera, r = document.getElementById("view").getBoundingClientRect();
    const p = c.state.doc.parts.find((q) => q.name === "Head");
    const v = new c.THREE.Vector3(...p.pos).project(c.camera);
    const vx = new c.THREE.Vector3(p.pos[0] + 0.3, p.pos[1], p.pos[2]).project(c.camera);
    return { x: r.left + ((v.x + 1) / 2) * r.width, y: r.top + ((1 - v.y) / 2) * r.height,
      dx: ((vx.x - v.x) / 2) * r.width, dy: (-(vx.y - v.y) / 2) * r.height };
  });
  let found = null;
  const len = Math.hypot(centre.dx, centre.dy);
  for (let s = 10; s < 220 && !found; s += 3) {
    const x = centre.x + (centre.dx / len) * s, y = centre.y + (centre.dy / len) * s;
    await page.mouse.move(x, y);
    const axis = await ev(() => window.__chimera.tc.axis);
    if (axis === "X") found = { x, y };
  }
  ok("found the X arrow of the move handle", !!found, found ? `at ${found.x.toFixed(0)},${found.y.toFixed(0)}` : "");
  if (found) {
    const b = await head();
    await page.mouse.down();
    for (let i = 1; i <= 8; i++) { await page.mouse.move(found.x + (centre.dx / len) * i * 8, found.y + (centre.dy / len) * i * 8); await page.waitForTimeout(16); }
    await page.mouse.up();
    await settle();
    const a = await head();
    ok("X arrow moves only x", a.pos[0] - b.pos[0] > 0.05 && Math.abs(a.pos[1] - b.pos[1]) < 1e-3 && Math.abs(a.pos[2] - b.pos[2]) < 1e-3,
      `${JSON.stringify(b.pos)} -> ${JSON.stringify(a.pos)}`);
  }

  // 5. the size handle: R, then find the Y handle above the part and pull it
  await page.keyboard.press("r");
  await settle();
  const c2 = await ev(() => {
    const c = window.__chimera, r = document.getElementById("view").getBoundingClientRect();
    const p = c.state.doc.parts.find((q) => q.name === "Head");
    const v = new c.THREE.Vector3(...p.pos).project(c.camera);
    return { x: r.left + ((v.x + 1) / 2) * r.width, y: r.top + ((1 - v.y) / 2) * r.height };
  });
  let fy = null;
  for (let s = 10; s < 220 && !fy; s += 3) {
    await page.mouse.move(c2.x, c2.y - s);
    if ((await ev(() => window.__chimera.tc.axis)) === "Y") fy = { x: c2.x, y: c2.y - s };
  }
  ok("found the Y handle of the size handles", !!fy);
  if (fy) {
    const b = await head();
    await page.mouse.down();
    for (let i = 1; i <= 6; i++) { await page.mouse.move(fy.x, fy.y - i * 8); await page.waitForTimeout(16); }
    await page.mouse.up();
    await settle();
    const a = await head();
    ok("size handle grows the sphere, evenly", a.size[0] > b.size[0] + 0.01 && a.size[0] === a.size[1] && a.size[1] === a.size[2],
      `${JSON.stringify(b.size)} -> ${JSON.stringify(a.size)}`);
  }

  // 6. add and delete by key, and undo them
  const n0 = await ev(() => window.__chimera.state.doc.parts.length);
  await page.keyboard.press("2");
  await settle();
  const n1 = await ev(() => window.__chimera.state.doc.parts.length);
  const newSel = await ev(() => { const s = window.__chimera.state; return s.doc.parts.find((p) => p.id === s.selId)?.type; });
  ok("key 2 adds a box and selects it", n1 === n0 + 1 && newSel === "box", `${n0} -> ${n1}, selected ${newSel}`);
  await page.keyboard.press("Delete");
  await settle();
  const n2 = await ev(() => window.__chimera.state.doc.parts.length);
  ok("Delete removes it", n2 === n0);
  await page.keyboard.press("Meta+z");
  await settle();
  ok("undo brings it back", (await ev(() => window.__chimera.state.doc.parts.length)) === n1);
  await page.keyboard.press("Meta+z");
  await settle();
  ok("undo again removes the add", (await ev(() => window.__chimera.state.doc.parts.length)) === n0);

  // 7. panel: change the head's blend with its number box
  await ev(() => window.__chimera.select(window.__chimera.state.doc.parts.find((p) => p.name === "Head").id));
  await settle();
  const blendInput = page.locator("#props .row").filter({ hasText: "Blend" }).first().locator("input.num");
  await blendInput.fill("0.25");
  await blendInput.press("Enter");
  await settle();
  ok("typing a blend value sets it", (await head()).blend === 0.25, String((await head()).blend));

  // 8. save as, then reload it from the server
  await page.click("#btn-saveas");
  await page.waitForSelector("#modal:not([hidden]) input");
  await page.fill("#modal input", "zz-test");
  await page.keyboard.press("Enter");
  await page.waitForTimeout(600);
  const list = await ev(() => fetch("/api/scenes").then((r) => r.json()));
  ok("save as writes the scene", list.some((s) => s.name === "zz-test"));
  ok("title shows the saved name", (await ev(() => document.getElementById("scene-name").textContent)).startsWith("zz-test"));
  const saved = await head();
  await page.goto(URL + "?scene=zz-test", { waitUntil: "load" });
  await page.waitForFunction(() => window.__chimera);
  await settle();
  const reloaded = await head();
  ok("reloading the saved scene gives the same head", JSON.stringify(reloaded) === JSON.stringify(saved));

  // 9. autosave: change something, wait, read _autosave
  await ev(() => { const c = window.__chimera; c.addPart("cone"); });
  await page.waitForTimeout(2200);
  const auto = await ev(() => fetch("/api/scenes/_autosave").then((r) => r.json()));
  const live = await ev(() => window.__chimera.state.doc.parts.length);
  ok("autosave caught the latest change", auto.parts.length === live, `${auto.parts.length} vs ${live}`);

  ok("no page errors", errors.length === 0, errors.slice(0, 5).join(" | "));
  console.log(out.join("\n"));
  await browser.close();
})();
