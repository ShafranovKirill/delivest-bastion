export const InfrastructureDialog = {
  mounted() {
    this.closeOnServer = () => this.pushEvent(this.el.dataset.closeEvent, {})
    this.el.addEventListener("close", this.closeOnServer)
    this.requestClose = (event) => {
      event.preventDefault()
      this.closeOnServer()
    }
    if (this.el.dataset.requestClose) {
      this.el.addEventListener("cancel", this.requestClose)
      this.el.addEventListener("bastion:request-dialog-close", this.requestClose)
    }
    this.el.showModal()
    this.step = this.el.querySelector("[data-dialog-step]")?.dataset.dialogStep
  },

  updated() {
    const heading = this.el.querySelector("[data-dialog-step]")
    if (heading && heading.dataset.dialogStep !== this.step) {
      this.step = heading.dataset.dialogStep
      requestAnimationFrame(() => {
        if (heading.isConnected && this.el.open && heading.dataset.dialogStep === this.step) {
          heading.focus()
        }
      })
    }
    if (!this.el.open || this.el.contains(document.activeElement)) return
    this.el.querySelector(".bs-infra-form :is(input, select, textarea):not([hidden])")?.focus()
  },

  destroyed() {
    this.el.removeEventListener("close", this.closeOnServer)
    this.el.removeEventListener("cancel", this.requestClose)
    this.el.removeEventListener("bastion:request-dialog-close", this.requestClose)
    const returnFocus = this.el.dataset.returnFocus
    requestAnimationFrame(() => {
      const trigger = document.getElementById(returnFocus)
      const modal = [...document.querySelectorAll("dialog:modal")].at(-1)
      if (trigger?.getClientRects().length && (!modal || modal.contains(trigger))) {
        trigger.focus({preventScroll: true})
      }
    })
  },
}
