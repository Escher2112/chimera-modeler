// Opens the modeler in a real browser (Chrome, the real GPU) and runs the self-test (and optionally the speed test).
// Needs playwright (npm i -D playwright). Usage:
//   node tests/browser-check.cjs [url] [--bench] [--shot out.png]
const { chromium } = require(process.env.PLAYWRIGHT_PATH || "playwright");   // npm i -D playwright, or point PLAYWRIGHT_PATH at a copy
(async () => {
  const args = process.argv.slice(2);
  const url = args.find((a) => a.startsWith("http")) || "http://127.0.0.1:8830/";
  const shot = args.includes("--shot") ? args[args.indexOf("--shot") + 1] : null;
  const browser = await chromium.launch({ channel: "chrome", headless: true, args: ["--use-angle=metal", "--ignore-gpu-blocklist", "--enable-gpu"] });
  const page = await browser.newPage({ viewport: { width: 1500, height: 900 } });
  const logs = [];
  page.on("console", (m) => logs.push(m.type() + ": " + m.text()));
  page.on("pageerror", (e) => logs.push("PAGEERROR: " + e.message));
  await page.goto(url + (url.includes("?") ? "&" : "?") + "selftest", { waitUntil: "load" });
  await page.waitForFunction(() => window.__chimeraSelfTest, null, { timeout: 60000 }).catch(() => {});
  const res = await page.evaluate(() => window.__chimeraSelfTest || null);
  const gpu = await page.evaluate(() => window.__chimera && window.__chimera.view.gpuName());
  console.log("GPU:", gpu);
  if (!res) console.log("NO SELFTEST RESULT");
  else {
    console.log(`selftest: ${res.total - res.failed}/${res.total} passed`);
    for (const r of res.results) console.log((r.ok ? "  ok  " : "  FAIL") + " " + r.name + "  got " + JSON.stringify(r.got) + " kind " + r.kind + " idx " + r.index + "  expect " + JSON.stringify(r.expect));
  }
  if (args.includes("--bench")) {
    await page.keyboard.press("Escape");
    const b = await page.evaluate(() => window.__chimera.doBench("20,100,300"));
    console.log("bench:", JSON.stringify(b));
  }
  if (shot) {
    await page.goto(url + (url.includes("?") ? "&" : "?") + "demo", { waitUntil: "load" });
    await page.waitForTimeout(2500);
    await page.screenshot({ path: shot });
    console.log("shot:", shot);
  }
  console.log("console:\n" + logs.slice(0, 40).join("\n"));
  await browser.close();
})();
