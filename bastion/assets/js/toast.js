export const ShadcnToast = {
  mounted() {
    this.updated()
  },

  updated() {
    const flashes = this.flashes()
    if (this.view) {
      this.view.update(flashes)
      return
    }
    if (this.loading || !flashes.length) return

    this.loading = import(this.el.dataset.widgetsUrl).then(({mountToaster}) => {
      if (!this.el.isConnected) return
      const mount = this.el.querySelector("[data-toast-mount]")
      this.view = mountToaster(mount)
      this.view.update(this.flashes())
    }).catch(() => {})
  },

  flashes() {
    return [...this.el.querySelectorAll("[data-bastion-flash]")].map(flash => ({
      key: flash.id,
      message: flash.querySelector("[data-flash-message]").textContent,
    }))
  },

  destroyed() {
    this.view?.destroy()
  },
}
