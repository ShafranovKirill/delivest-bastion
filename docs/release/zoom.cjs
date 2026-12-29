const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const path = require("node:path")
const extension = path.join(__dirname,"zoom")
async function run(context) {
  const worker = context.serviceWorkers()[0] || await context.waitForEvent("serviceworker")
  const {page,visit} = await require("../shell/login.cjs")(context)
  await page.bringToFront()
  for (const factor of [1.25,1.5,2]) {
    await worker.evaluate(async factor=>{
      const [tab] = await chrome.tabs.query({active:true,lastFocusedWindow:true})
      await chrome.tabs.setZoom(tab.id,factor)
    },factor)
    await page.waitForFunction(f=>Math.abs(devicePixelRatio-f)<0.01,factor,{timeout:3000})
    for(const [path,url] of require("./routes.cjs")) {
      await visit(url)
      await page.evaluate(()=>document.fonts.ready)
      for(const mode of ["light","dark"]) {
        assert(await page.evaluate(mode=>{
          document.documentElement.dataset.theme=mode
          return document.documentElement.scrollWidth<=innerWidth+1
        },mode),path)
      }
    }
    console.log(factor,await page.evaluate(()=>[innerWidth,devicePixelRatio]))
  }
}
chromium.launchPersistentContext("",{
  executablePath:process.env.CHROMIUM,headless:true,viewport:{width:1280,height:800},
  args:[`--disable-extensions-except=${extension}`,`--load-extension=${extension}`]
}).then(async context=>{
  try { await run(context) } finally { await context.close() }
})
