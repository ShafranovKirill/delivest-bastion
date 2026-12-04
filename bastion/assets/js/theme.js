const root = document.documentElement
const preference = matchMedia("(prefers-color-scheme: dark)")
const themeKey = "phx:theme"

function storedTheme() {
  try {
    return localStorage.getItem(themeKey) || localStorage.getItem("theme")
  } catch {
    return null
  }
}

export function applyTheme(value, store = false) {
  const explicit = value === "light" || value === "dark"
  root.dataset.theme = explicit ? value : preference.matches ? "dark" : "light"
  root.dataset.themeSource = explicit ? "user" : "system"

  if (store) {
    try {
      localStorage.setItem(themeKey, explicit ? value : "system")
    } catch {}
  }

  const selected = explicit ? value : "system"
  for (const button of document.querySelectorAll("[data-phx-theme]")) {
    button.setAttribute("aria-pressed", String(button.dataset.phxTheme === selected))
  }
}

export function bootTheme() {
  applyTheme(storedTheme())
  try {
    if (localStorage.getItem("bastion:sidebar_collapsed") === "true") {
      root.setAttribute("data-sidebar-collapsed", "")
    }
  } catch {}
}

export function installTheme() {
  if (!root.hasAttribute("data-theme")) bootTheme()
  preference.addEventListener("change", () => {
    if (root.dataset.themeSource === "system") applyTheme("system")
  })
  window.addEventListener("storage", event => {
    if (event.key === themeKey) applyTheme(event.newValue)
  })
}

export function syncThemeControls() {
  applyTheme(root.dataset.themeSource === "user" ? root.dataset.theme : "system")
}
