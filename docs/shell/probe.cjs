const {chromium} = require("playwright")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const roles = require("../inventory/roles.json")
const base = "http://localhost:49126"
const output = name => path.join(__dirname, name)
async function run(browser) {
  const page = await browser.newPage({viewport:{width:1280,height:800},serviceWorkers:"block"})
  page.setDefaultTimeout(4500)
  page.on("pageerror", e => console.error(e.message))
  await page.route("**/*", route => {
    const {origin,pathname} = new URL(route.request().url())
    const ref = origin === "https://reference.test"
    if (!ref && origin !== base) return route.abort()
    if (ref && pathname.endsWith(".js")) return route.abort()
    if (ref || /^\/(assets|fonts)\//.test(pathname)) {
      const file = (ref ? process.env.REFERENCE : "priv/static") + pathname
      return fs.existsSync(file) ? route.fulfill({path:file}) : route.abort()
    }
    return route.continue()
  })
  const results = {}
  async function check(app, mode) {
    await page.evaluate(() => document.fonts.ready)
    const result = await page.evaluate(names => {
      const root = getComputedStyle(document.documentElement)
      const title = getComputedStyle(document.querySelector("h1"))
      const sidebar = getComputedStyle(document.querySelector("#main-sidebar"))
      return {
        tokens:Object.fromEntries(names.map(k=>[k,root.getPropertyValue("--staff-"+k).trim()])),
        page:getComputedStyle(document.body).backgroundColor, surface:sidebar.backgroundColor,
        text:title.color, size:title.fontSize, weight:title.fontWeight, line:title.lineHeight,
        inter:document.fonts.check("620 22px Inter","Ноды")
      }
    },Object.keys(roles[mode]))
    assert.deepEqual(result.tokens,roles[mode])
    assert.equal(result.inter,true)
    results[app+mode] = result
    await page.screenshot({path:output(app+"-"+mode+".png")})
  }
  await page.goto("https://reference.test/reference.html")
  for (const mode of ["light","dark"]) {
    await page.evaluate(mode=>document.documentElement.dataset.theme=mode,mode)
    await page.waitForTimeout(350)
    await check("delivest",mode)
  }
  await page.addInitScript(()=>requestAnimationFrame(function first(){
    if(!document.body || !getComputedStyle(document.documentElement).getPropertyValue("--staff-page")) return requestAnimationFrame(first)
    window.firstTheme = document.documentElement.dataset.theme
  }))
  await page.goto(base+"/login")
  await page.fill("[name='session[login]']","admin")
  await page.fill("[name='session[password]']","secret")
  await page.click("#login-form button[type=submit]")
  await page.waitForSelector("#login-code-form")
  await page.fill(".bs-code-input",fs.readFileSync(process.env.PROBE_CODE,"utf8"))
  await page.click("#login-code-submit")
  await page.waitForSelector(".phx-connected h1")
  for(const mode of ["light","dark"]) {
    await page.click("#staff-profile-trigger")
    await page.click('[data-phx-theme="'+mode+'"]')
    await page.reload()
    await page.waitForSelector(".phx-connected h1")
    await page.waitForFunction(()=>window.firstTheme)
    assert.equal(await page.evaluate(()=>window.firstTheme),mode)
    await check("bastion",mode)
    assert.deepEqual(results["bastion"+mode],results["delivest"+mode])
  }
  for(const url of ["/instances?q=n","/nodes","/landing?tab=leads","/landing","/settings/s3"]) {
    await page.goto(base+url)
    await page.waitForSelector(".phx-connected h1")
    assert.equal(await page.locator("h1").count(),1)
    assert.equal(await page.locator("[data-slot=breadcrumb]").count(),0)
    if(url.includes("tab=leads")) {
      await page.waitForURL(base+"/leads")
      assert.equal(await page.innerText("h1"),"Заявки")
      assert.equal(await page.locator(".bs-page-tabs:visible").count(),0)
    }
    if(url==="/landing") {
      for(const title of ["Обзор","Лендинг"]) {
        assert.equal(await page.innerText("h1"),title)
        assert.equal(await page.locator(".bs-page-tabs:visible").count(),1)
        await page.click("#header-sidebar-toggle")
      }
    }
    if(url.startsWith("/instances")) {
      await page.setViewportSize({width:360,height:320})
      await page.waitForTimeout(400)
      const link = page.locator("main a[href^='/instances/']").last()
      await link.evaluate(el=>el.scrollIntoView({block:"center"}))
      const y = await page.evaluate(()=>scrollY)
      assert.ok(y>0)
      await link.click()
      await page.click("#staff-header-back")
      await page.waitForURL(base+url)
      await page.waitForFunction(y=>scrollY===y,y)
    }
    await page.setViewportSize({width:360,height:740})
    await page.waitForTimeout(350)
    assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),360,url)
    await page.click("#header-sidebar-toggle")
    await page.waitForSelector("#main-sidebar[aria-modal=true]")
    await page.keyboard.press("Escape")
    assert.equal(await page.locator("#main-sidebar").isVisible(),false)
    await page.setViewportSize({width:1280,height:800})
  }
  await page.click("#staff-profile-trigger")
  await page.click("[data-phx-theme=system]")
  for(const colorScheme of ["dark","light"]) {
    await page.emulateMedia({colorScheme})
    await page.waitForSelector('html[data-theme="'+colorScheme+'"]')
  }
  await page.context().setOffline(true)
  await page.evaluate(()=>window.liveSocket.getSocket().conn.close())
  await page.waitForSelector("#client-error:visible, #server-error:visible",{timeout:12000})
  await page.context().setOffline(false)
  await page.waitForSelector(".phx-connected h1",{timeout:12000})
  await page.waitForSelector("#client-error:visible, #server-error:visible",{state:"hidden"})
  fs.writeFileSync(output("computed.json"), JSON.stringify(results,null,2)+"\n")
  console.log("OK")
}
chromium.launch({channel:"chrome"}).then(async browser=>{
  try { await run(browser) } finally { await browser.close() }
})
