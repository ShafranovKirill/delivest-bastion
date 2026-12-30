const fs = require("node:fs")
const ids = JSON.parse(fs.readFileSync(process.env.PROBE_CODE+".json"))
const routes = [...fs.readFileSync("lib/bastion_web/router.ex","utf8").matchAll(/live "([^"]+)"/g)].map(m=>m[1])
module.exports = routes.map(path=>{
  const id = ids[path] || ids[path.split("/:")[0]]
  assertId(path,id)
  return [path,path.replace(":id",id)]
})
function assertId(path,id) {
  if(path.includes(":id") && !id) throw new Error("Missing fixture for "+path)
}
