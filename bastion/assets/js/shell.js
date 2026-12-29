import {applyTheme, syncThemeControls} from "./theme"
import {enhanceCommand, installCommand} from "./command"

const root = document.documentElement
const recoveryKey = "bastion:overview-sheet-after-reconnect"
const desktop = matchMedia("(min-width: 720px)")
const sidebar = () => document.getElementById("main-sidebar")
const sidebarTrigger = () => document.getElementById("header-sidebar-toggle")
const mobileOpen = () => !desktop.matches && root.hasAttribute("data-sidebar-open")
const visible = element => Boolean(element?.getClientRects().length)
const controls = container => [...container.querySelectorAll("a[href], button:not(:disabled), input:not(:disabled)")].filter(visible)

function syncSidebar() {
  const expanded = desktop.matches ? !root.hasAttribute("data-sidebar-collapsed") : mobileOpen()
  const button = sidebarTrigger()
  if (!button) return

  const label = expanded ? button.dataset.collapseLabel : button.dataset.expandLabel
  button.setAttribute("aria-expanded", String(expanded))
  button.setAttribute("aria-label", label)
  button.title = label
  document.querySelector(".staff-shell-content").inert = mobileOpen()
  if (mobileOpen()) {
    sidebar().setAttribute("role", "dialog")
    sidebar().setAttribute("aria-modal", "true")
  } else {
    sidebar().removeAttribute("role")
    sidebar().removeAttribute("aria-modal")
  }
}

function closeSidebar(restoreFocus) {
  const open = mobileOpen()
  root.removeAttribute("data-sidebar-open")
  syncSidebar()
  if (open && restoreFocus) sidebarTrigger()?.focus({preventScroll: true})
}

function toggleSidebar() {
  if (desktop.matches) {
    const collapsed = root.toggleAttribute("data-sidebar-collapsed")
    try {
      localStorage.setItem("bastion:sidebar_collapsed", String(collapsed))
    } catch {}
    syncSidebar()
  } else if (mobileOpen()) {
    closeSidebar(true)
  } else {
    root.setAttribute("data-sidebar-open", "")
    syncSidebar()
    document.getElementById("sidebar-home")?.focus()
  }
}

let registryMenus
const enhancedMenus = new Map()

function warmRegistry(event) {
  const trigger = event.target.closest("[data-row-menu][data-widgets-url]")
  if (trigger && !registryMenus) {
    import(trigger.dataset.widgetsUrl).then(module => {registryMenus = module}).catch(() => {})
  }
}

const menuTrigger = "[data-row-menu], [data-profile-trigger]"
const openMenus = () => [...document.querySelectorAll(menuTrigger)].filter(button =>
  button.getAttribute("aria-expanded") === "true")

function controlsForFallback(content) {
  return [...content.querySelectorAll("button, a[href]")]
}

function setMenu(button, open, restoreFocus = false) {
  const content = document.getElementById(button.getAttribute("aria-controls"))
  if (!content) return

  button.setAttribute("aria-expanded", String(open))

  if (open && registryMenus && button.matches("[data-row-menu]")) {
    if (enhancedMenus.has(button)) return
    content.hidden = true
    const mount = document.createElement("span")
    document.body.append(mount)
    const close = returnFocus => setMenu(button, false, returnFocus)
    const destroy = registryMenus.mountMenu(mount, button, controlsForFallback(content), close)
    enhancedMenus.set(button, () => {
      queueMicrotask(() => {
        destroy()
        mount.remove()
      })
    })
    return
  }

  enhancedMenus.get(button)?.()
  enhancedMenus.delete(button)
  content.hidden = !open
  if (open) controls(content)[0]?.focus()
  else if (restoreFocus) button.focus({preventScroll: true})
}

const dialogTriggers = new WeakMap()

function openDialog(id, trigger) {
  const dialog = document.getElementById(id)
  if (!dialog || dialog.open) return
  dialogTriggers.set(dialog, trigger)
  dialog.showModal()
  if (id === "bastion-command") enhanceCommand(dialog)
}

function dismissDialog(dialog) {
  if (dialog.dataset.requestClose) dialog.dispatchEvent(new Event("bastion:request-dialog-close"))
  else dialog.close()
}

function restoreDialogTopLayer() {
  const dialog = document.querySelector(".bs-dialog[open]")
  if (!dialog || dialog.matches(":modal")) return

  // Reordering a LiveView row can detach its dialog from the browser top layer
  // even when the open attribute is retained.
  dialog.removeAttribute("open")
  dialog.showModal()
}

function restoreDialogFocus(event) {
  const dialog = event.target
  if (!dialog.matches(".bs-dialog")) return
  if (dialog.matches(".bs-sheet")) clearSheetRecovery()
  requestAnimationFrame(() => {
    const topDialog = [...document.querySelectorAll("dialog:modal")].at(-1)
    const trigger = dialogTriggers.get(dialog)
    const target = visible(trigger) ? trigger : document.getElementById(dialog.dataset.returnFocus)
    if (visible(target) && (!topDialog || topDialog.contains(target))) target.focus({preventScroll: true})
  })
}

function rememberOpenSheet() {
  const sheet = document.querySelector(".bs-sheet[open]")
  if (!sheet) return
  try {
    sessionStorage.setItem(recoveryKey, sheet.id)
  } catch {}
}

function clearSheetRecovery() {
  try {
    sessionStorage.removeItem(recoveryKey)
  } catch {}
}

function restoreOpenSheet() {
  if (location.pathname !== "/" || !document.querySelector("[data-phx-main].phx-connected")) return
  let id
  try {
    id = sessionStorage.getItem(recoveryKey)
  } catch {}
  if (!id) return
  clearSheetRecovery()
  const sheet = document.getElementById(id)
  if (sheet?.matches(".bs-sheet")) openDialog(id)
}

let pendingAction
let confirmedAction

function requestActionConfirmation(event) {
  if (event.defaultPrevented) return

  const form = event.type === "submit" ? event.target : null
  const button = form ? event.submitter : event.target.closest("button[data-action-confirm]")
  // Submit buttons use the form event so constraint validation and Enter both work.
  if (!form && button?.type === "submit" && button.form) return

  const source = button?.matches("[data-action-confirm]") ? button : form
  const message = source?.dataset.actionConfirm
  if (!message || source === confirmedAction) return

  const dialog = document.getElementById("infrastructure-action-confirmation")
  event.preventDefault()
  event.stopImmediatePropagation()
  if (!dialog || dialog.open || button?.disabled) return

  document.getElementById("infrastructure-action-description").textContent = message
  pendingAction = {source, form, button, message, key: source.dataset.actionKey}
  const menu = button?.closest("[data-slot='dropdown-menu-content']")
  const trigger = menu ? document.querySelector(`[aria-controls="${menu.id}"]`) : button
  openDialog(dialog.id, visible(trigger) ? trigger : document.activeElement)
}

function acceptAction(dialog) {
  const action = pendingAction
  pendingAction = undefined
  dialog.close()
  if (!action) return

  const {source, form, button, message, key} = action
  const view = source.closest("[data-phx-main]")
  if (!source.isConnected || !view?.classList.contains("phx-connected") ||
      source.dataset.actionConfirm !== message || source.dataset.actionKey !== key || button?.disabled ||
      (button && form && button.form !== form)) return

  confirmedAction = source
  try {
    if (form) form.requestSubmit(button || undefined)
    else button.click()
  } finally {
    confirmedAction = undefined
  }
}

function onClick(event) {
  const target = event.target
  const accept = target.closest("[data-accept-action]")
  if (accept) acceptAction(accept.closest("dialog"))

  if (target.closest("[data-sidebar-action]")) {
    toggleSidebar()
  } else if (target.closest("[data-sidebar-dismiss]")) {
    closeSidebar(true)
  }

  const theme = target.closest("[data-phx-theme]")?.dataset.phxTheme
  if (theme) applyTheme(theme, true)

  const trigger = target.closest(menuTrigger)
  const dialogTrigger = target.closest("[data-open-dialog]")
  const closeTrigger = target.closest("[data-close-dialog]")
  for (const button of openMenus()) {
    const menu = document.getElementById(button.getAttribute("aria-controls"))
    if (!enhancedMenus.has(button) && button !== trigger && (dialogTrigger || !menu.contains(target))) setMenu(button, false)
  }
  if (trigger) setMenu(trigger, trigger.getAttribute("aria-expanded") !== "true")
  if (dialogTrigger) openDialog(dialogTrigger.dataset.openDialog, dialogTrigger)
  if (closeTrigger) closeTrigger.closest("dialog")?.close()
  if (target.matches("dialog.bs-dialog")) {
    const rect = target.getBoundingClientRect()
    if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) {
      dismissDialog(target)
    }
  }

  if (mobileOpen() && target.closest("#main-sidebar a")) closeSidebar(true)
}

function stepFocus(items, index, event) {
  if (!items.length) return
  const next = {
    ArrowDown: (index + 1) % items.length,
    ArrowUp: (index + items.length - 1) % items.length,
    Home: 0,
    End: items.length - 1,
  }[event.key]
  if (next === undefined) return
  event.preventDefault()
  items[next].focus()
}

function onKeydown(event) {
  if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "k" &&
      !document.querySelector("dialog[open]")) {
    const trigger = document.getElementById("command-trigger")
    if (!trigger) return
    event.preventDefault()
    closeSidebar(false)
    openMenus().forEach(button => setMenu(button, false))
    openDialog("bastion-command")
    return
  }

  if (event.key === "Escape") {
    const dialog = event.target.closest(".bs-dialog:modal") || document.querySelector(".bs-dialog:modal")
    if (dialog) {
      event.preventDefault()
      dismissDialog(dialog)
      return
    }
  }

  const trigger = event.target.closest(menuTrigger)
  if (trigger && event.key === "ArrowDown") {
    event.preventDefault()
    setMenu(trigger, true)
    return
  }

  const menu = openMenus().find(button => {
    const content = document.getElementById(button.getAttribute("aria-controls"))
    return content.contains(event.target) || button === event.target
  })
  if (menu) {
    if (event.key === "Escape") {
      event.preventDefault()
      setMenu(menu, false, true)
      return
    }
    const items = controls(document.getElementById(menu.getAttribute("aria-controls")))
    stepFocus(items, items.indexOf(document.activeElement), event)
  }

  if (!mobileOpen()) return
  if (event.key === "Escape") {
    event.preventDefault()
    closeSidebar(true)
  } else if (event.key === "Tab") {
    const items = controls(sidebar())
    const edge = event.shiftKey ? items[0] : items.at(-1)
    if (event.target === edge) {
      event.preventDefault()
      const next = event.shiftKey ? items.at(-1) : items[0]
      next?.focus()
    }
  }
}

export function installShell() {
  window.addEventListener("click", requestActionConfirmation, true)
  window.addEventListener("submit", requestActionConfirmation, true)
  // Only restore the exact list that opened this card, once, in this tab.
  let origin
  let restore
  document.addEventListener("click", event => {
    const link = event.target.closest("a[data-phx-link='redirect'], a[data-phx-link='patch'][href^='/leads']")
    if (!link || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    if (link.id === "staff-header-back" && origin && (location.pathname === origin.card || location.pathname.startsWith(origin.card + "/"))) {
      link.href = origin.url
      restore = origin.y
    } else {
      restore = null
    }
    if (/^\/(instances|nodes|domains|operations|leads|monitoring\/incidents|monitoring\/checks)$/.test(location.pathname)) {
      const destination = new URL(link.href)
      const list = location.pathname
      if (destination.origin === location.origin && (destination.pathname.startsWith(list + "/") || (list === "/monitoring/checks" && /^\/(nodes|instances)\//.test(destination.pathname)))) {
        origin = {url: location.href, y: window.scrollY, card: destination.pathname.split("/").slice(0, list === "/monitoring/incidents" ? 4 : 3).join("/")}
      }
    }
  }, true)
  window.addEventListener("phx:page-loading-stop", event => {
    if (["redirect", "patch"].includes(event.detail?.kind) && restore != null) {
      const y = restore
      restore = origin = null
      requestAnimationFrame(() => window.scrollTo(0, y))
    }
  })
  document.addEventListener("click", onClick)
  document.addEventListener("pointerover", warmRegistry)
  document.addEventListener("focusin", warmRegistry)
  document.addEventListener("keydown", onKeydown)
  document.addEventListener("close", restoreDialogFocus, true)
  document.addEventListener("focusin", event => {
    for (const button of openMenus()) {
      const content = document.getElementById(button.getAttribute("aria-controls"))
      if (!enhancedMenus.has(button) && event.target !== button && !content.contains(event.target)) setMenu(button, false)
    }
  })
  desktop.addEventListener("change", () => closeSidebar(false))
  window.addEventListener("phx:page-loading-start", event => {
    if (event.detail?.kind === "error") rememberOpenSheet()
    if (["redirect", "patch"].includes(event.detail?.kind)) {
      clearSheetRecovery()
      closeSidebar(true)
      openMenus().forEach(button => setMenu(button, false))
      document.querySelectorAll(".bs-dialog[open]").forEach(dialog => dialog.close())
    }
  })
  const sync = () => {
    syncSidebar()
    syncThemeControls()
    restoreOpenSheet()
    restoreDialogTopLayer()
  }
  window.addEventListener("phx:page-loading-stop", sync)
  document.addEventListener("phx:update", () => {
    for (const [trigger, destroy] of enhancedMenus) {
      if (!trigger.isConnected) {
        destroy()
        enhancedMenus.delete(trigger)
      }
    }
    sync()
  })
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", sync)
  else sync()
  installCommand()

  document.addEventListener("submit", event => {
    const button = event.target.matches("#login-form, #login-code-form") && event.submitter
    if (!button) return
    button.dataset.originalLabel = button.textContent.trim()
    button.textContent = button.getAttribute("phx-disable-with")
    button.disabled = true
  })
  window.addEventListener("pageshow", () => {
    for (const button of document.querySelectorAll("[data-original-label]")) {
      button.textContent = button.dataset.originalLabel
      button.disabled = false
    }
  })
}
