const fs = require("node:fs")
const base = "http://localhost:49126"
module.exports = async function login(browser) {
  const page = await browser.newPage({viewport:{width:1280,height:800},serviceWorkers:"block"})
  page.setDefaultTimeout(4500)
  page.on("pageerror", e => console.error(e.message))
  await page.route("**/*", route => {
    const {origin,pathname} = new URL(route.request().url())
    if (origin !== base) return route.abort()
    if (/^\/(assets|fonts)\//.test(pathname)) {
      const file = "priv/static" + pathname
      return fs.existsSync(file) ? route.fulfill({path:file}) : route.abort()
    }
    return route.continue()
  })
  await page.goto(base+"/login")
  await page.fill("[name='session[login]']","admin")
  await page.fill("[name='session[password]']","secret")
  await page.click("#login-form button[type=submit]")
  await page.waitForSelector("#login-code-form")
  await page.fill(".bs-code-input",fs.readFileSync(process.env.PROBE_CODE,"utf8"))
  await page.click("#login-code-submit")
  await page.waitForSelector(".phx-connected h1")
  async function visit(url) {
    await page.goto(base+url)
    await page.waitForSelector(".phx-connected h1")
  }
  return {page,visit,base}
}
