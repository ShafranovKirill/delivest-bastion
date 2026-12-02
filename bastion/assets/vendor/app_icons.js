const plugin = require("tailwindcss/plugin")
const fs = require("fs")
const path = require("path")

// Multi-color application icons copied from icons/admin/* in the Delivest admin.
// They follow the same class-name convention as heroicons: `app-<name>`.
const iconsDir = path.join(__dirname, "../icons")

module.exports = plugin(function({matchComponents, theme}) {
  if (!fs.existsSync(iconsDir)) return

  let values = {}
  fs.readdirSync(iconsDir).forEach(file => {
    if (!file.endsWith(".svg")) return
    let name = path.basename(file, ".svg")
    values["app-" + name] = {
      name,
      fullPath: path.join(iconsDir, file),
      optimized: false
    }
  })

  matchComponents({
    icon: value => {
      let size = theme("spacing[5]")
      let path_ = fs.readFileSync(value.fullPath)
      return [
        { "--icon-path": `url("data:image/svg+xml;base64,${path_.toString("base64")}")` },
        {
          "background-image": "var(--icon-path)",
          "background-repeat": "no-repeat",
          "background-position": "center",
          "background-size": "100% 100%",
          "width": size,
          "height": size,
          "aspect-ratio": "1 / 1"
        }
      ]
    }
  }, { values })
})
