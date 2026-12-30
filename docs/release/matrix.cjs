const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const routes = require("./routes.cjs")
const widths = [360,390,768,1024,1280,1440,1920, ...[480,570,640,720,900,1024].flatMap(w=>[w-1,w,w+1]), 853]
async function run(browser) {
  const {page,visit,base} = await require("../shell/login.cjs")(browser)
  await page.emulateMedia({reducedMotion:"reduce"})
  const failures = []
  page.on("pageerror", e=>failures.push(e.message))
  await page.context().grantPermissions(["clipboard-read","clipboard-write"],{origin:base})
  for(const [path,url] of routes) {
    try {
      await visit(url)
      assert.equal(new URL(page.url()).pathname,url)
      assert.equal(await page.locator("h1").count(),1)
      if(path==="/landing/links") {
        const copy = page.locator("button[data-url]").first()
        await copy.click()
        await page.waitForFunction(()=>document.querySelector("button[data-url]").innerText.includes("Скопировано"))
        assert.equal(await page.evaluate(()=>navigator.clipboard.readText()),await copy.getAttribute("data-url"))
      }
      for(const width of new Set(widths)) {
        await page.setViewportSize({width,height:800})
        await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve()))))
        const errors = await page.evaluate(async roles=>{
          await document.fonts.ready
          const root = document.documentElement
          const problems = []
          for(const [mode,tokens] of Object.entries(roles)) {
            root.dataset.theme=mode
            const style=getComputedStyle(root)
            if(Object.entries(tokens).some(([k,v])=>style.getPropertyValue("--staff-"+k).trim()!==v)) problems.push(mode)
            const toggle = document.querySelector("#header-sidebar-toggle").getBoundingClientRect()
            if(Math.abs(toggle.width-32)>1 || Math.abs(toggle.height-32)>1) problems.push("toggle")
            const title = getComputedStyle(document.querySelector("h1"))
            const size = Math.min(22,Math.max(19,innerWidth*.02))
            if(Math.abs(parseFloat(title.fontSize)-size)>.1 || title.fontWeight!=="620" ||
              !document.fonts.check("620 22px Inter","Ноды") || style.fontSize!=="16px") problems.push("type")
            if(root.scrollWidth>innerWidth+1) problems.push(root.scrollWidth)
          }
          return problems
        },require("../inventory/roles.json"))
        if(errors.length) failures.push([path,width,errors])
      }
    } catch(e) { failures.push([path,e.message.slice(0,160)]) }
  }
  await page.context().setOffline(true)
  await page.evaluate(()=>window.liveSocket.getSocket().conn.close())
  await page.waitForSelector("#client-error:visible, #server-error:visible",{timeout:12000})
  await page.context().setOffline(false)
  await page.waitForSelector(".phx-connected h1",{timeout:12000})
  await page.waitForSelector("#client-error:visible, #server-error:visible",{state:"hidden"})
  console.log(routes.length,new Set(widths).size,JSON.stringify(failures))
  assert.equal(failures.length,0)
}
chromium.launch({channel:"chrome"}).then(async browser=>{
  try { await run(browser) } finally { await browser.close() }
})
