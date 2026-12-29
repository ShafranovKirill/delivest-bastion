// Keep the active section across DOM patches. Never persist credentials outside the form.
export const DraftForm = {
  mounted() {
    this.active = "0"
    this.revision = this.el.dataset.revision
    this.listeners = new AbortController()
    const capture = {capture: true, signal: this.listeners.signal}
    const dialog = this.el.closest("dialog")
    const guard = event => {
      if (!this.dirty) return
      if (window.confirm("Выйти без сохранения изменений?")) {
        this.dirty = false
      } else {
        event.preventDefault()
        event.stopImmediatePropagation()
      }
    }
    this.el.addEventListener("input", () => { this.dirty = true }, capture)
    this.el.addEventListener("click", event => {
      const button = event.target.closest("[data-panel]")
      if (button) this.select(button.dataset.panel)
    }, capture)
    this.el.addEventListener("invalid", event => this.reveal(event.target), capture)
    this.el.addEventListener("submit", event => {
      if (this.pending || this.el.classList.contains("phx-submit-loading")) {
        event.preventDefault()
        event.stopImmediatePropagation()
        return
      }
      this.pending = true
      queueMicrotask(() => { this.pending = false })
    }, capture)
    this.observer = new MutationObserver(() => {
      if (!this.el.classList.contains("phx-submit-loading")) {
        const error = this.el.querySelector('[aria-invalid="true"]')
        if (error) {
          this.reveal(error)
          error.focus()
        }
      }
    })
    this.observer.observe(this.el, {attributes: true, attributeFilter: ["class"]})
    window.addEventListener("beforeunload", event => {
      if (this.dirty) {
        event.preventDefault()
        event.returnValue = ""
      }
    }, capture)
    window.addEventListener("click", event => {
      if (event.target.closest("[data-discard],a[data-phx-link]") ||
          (dialog?.contains(event.target) && event.target.closest('[phx-click="cancel_client"]'))) guard(event)
    }, capture)
    for (const name of ["cancel", "bastion:request-dialog-close"]) {
      dialog?.addEventListener(name, guard, capture)
    }
  },

  reveal(input) {
    const panel = input.closest("[data-form-panel]")
    if (panel) this.select(panel.dataset.formPanel)
  },

  select(index) {
    this.active = index
    for (const button of this.el.querySelectorAll("[data-panel]")) {
      button.setAttribute("aria-pressed", String(button.dataset.panel === index))
    }
    for (const panel of this.el.querySelectorAll("[data-form-panel]")) {
      panel.hidden = panel.dataset.formPanel !== index
    }
  },

  updated() {
    if (this.revision !== this.el.dataset.revision) {
      this.revision = this.el.dataset.revision
      this.dirty = false
      for (const field of this.el.querySelectorAll('input[type="password"]')) field.value = ""
    }
    this.select(this.active)
  },

  destroyed() {
    this.listeners.abort()
    this.observer.disconnect()
  },
}
