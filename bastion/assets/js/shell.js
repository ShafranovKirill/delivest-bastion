// Admin shell behaviour, ported from the Delivest staff app (assets/js/app.js).
// The sidebar state lives on <html> so it survives LiveView navigation.
const root = document.documentElement;

const shellDesktop = () => window.matchMedia("(min-width: 720px)").matches;

function syncSidebarToggle() {
  const expanded = shellDesktop()
    ? !root.hasAttribute("data-sidebar-collapsed")
    : root.hasAttribute("data-sidebar-open");
  document.querySelectorAll("[data-sidebar-toggle]").forEach((button) => {
    const label = expanded ? button.dataset.collapseLabel : button.dataset.expandLabel;
    button.setAttribute("aria-expanded", String(expanded));
    button.setAttribute("aria-label", label);
    button.title = label;
  });
}

function focusVisibleSidebarToggle(active) {
  if (!active?.closest("#main-sidebar, #staff-header-sidebar-controls")) return;
  if (active.getClientRects().length) return;
  const button = [...document.querySelectorAll("[data-sidebar-toggle]")]
    .find((toggle) => toggle.getClientRects().length);
  button?.focus({ preventScroll: true });
}

const sidebarFocusKey = "bastion:sidebar-return-focus";
let pendingSidebarFocus = sessionStorage.getItem(sidebarFocusKey) === "1";

function restoreSidebarFocus() {
  if (!pendingSidebarFocus) return;
  requestAnimationFrame(() => {
    const button = document.getElementById("header-sidebar-toggle");
    if (button?.getClientRects().length) button.focus({ preventScroll: true });
    pendingSidebarFocus = false;
    sessionStorage.removeItem(sidebarFocusKey);
  });
}

export function setProfileOpen(open) {
  const button = document.querySelector("[data-profile-trigger]");
  const menu = document.querySelector("[data-profile-menu]");
  if (!button || !menu) return;
  button.setAttribute("aria-expanded", String(open));
  menu.hidden = !open;
  if (open) requestAnimationFrame(() => menu.querySelector("a, button")?.focus());
}

function closeMobileSidebar(returnFocus) {
  const focused = document.activeElement;
  root.removeAttribute("data-sidebar-open");
  syncSidebarToggle();
  focusVisibleSidebarToggle(focused);
  if (returnFocus) document.getElementById("header-sidebar-toggle")?.focus({ preventScroll: true });
}

export function installShell() {
  window.addEventListener("sidebar:toggle", () => {
    const focused = document.activeElement;
    if (shellDesktop()) {
      const collapsed = root.toggleAttribute("data-sidebar-collapsed");
      localStorage.setItem("bastion:sidebar_collapsed", collapsed);
    } else {
      const open = root.toggleAttribute("data-sidebar-open");
      if (open) document.getElementById("sidebar-home")?.focus({ preventScroll: true });
      else document.getElementById("header-sidebar-toggle")?.focus({ preventScroll: true });
    }
    syncSidebarToggle();
    focusVisibleSidebarToggle(focused);
  });

  window.addEventListener("sidebar:toggle-open", () => {
    const focused = document.activeElement;
    root.toggleAttribute("data-sidebar-open");
    syncSidebarToggle();
    focusVisibleSidebarToggle(focused);
    if (!root.hasAttribute("data-sidebar-open"))
      document.getElementById("header-sidebar-toggle")?.focus({ preventScroll: true });
  });

  document.addEventListener("click", (event) => {
    const themeButton = event.target.closest(".foundation-shell button[data-phx-theme]");
    themeButton?.dispatchEvent(new Event("phx:set-theme", { bubbles: true }));
    if (event.target.closest("[data-profile-trigger]")) {
      const button = document.querySelector("[data-profile-trigger]");
      setProfileOpen(button?.getAttribute("aria-expanded") !== "true");
    } else if (!event.target.closest("#staff-profile")) {
      setProfileOpen(false);
    }

    if (
      !shellDesktop() &&
      root.hasAttribute("data-sidebar-open") &&
      event.target.closest("#main-sidebar a")
    ) {
      pendingSidebarFocus = true;
      sessionStorage.setItem(sidebarFocusKey, "1");
      closeMobileSidebar(true);
    }
  });

  document.addEventListener("focusin", (event) => {
    if (!event.target.closest("#staff-profile")) setProfileOpen(false);
  });

  document.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return;

    const button = document.querySelector("[data-profile-trigger]");
    if (button?.getAttribute("aria-expanded") === "true") {
      event.preventDefault();
      setProfileOpen(false);
      button.focus();
      return;
    }

    if (root.hasAttribute("data-sidebar-open")) {
      event.preventDefault();
      closeMobileSidebar(true);
    }
  });

  window.addEventListener("resize", syncSidebarToggle);
  window.addEventListener("phx:page-loading-start", (event) => {
    if (["redirect", "patch"].includes(event.detail?.kind)) {
      root.removeAttribute("data-sidebar-open");
      setProfileOpen(false);
      syncSidebarToggle();
    }
  });
  window.addEventListener("phx:page-loading-stop", () => {
    syncSidebarToggle();
    restoreSidebarFocus();
  });

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", () => {
      syncSidebarToggle();
      restoreSidebarFocus();
    });
  } else {
    syncSidebarToggle();
    restoreSidebarFocus();
  }
}
