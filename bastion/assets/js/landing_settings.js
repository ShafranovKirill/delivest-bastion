// A LiveView navigation keeps the page's ordinary draft in memory.
// The draft excludes the replacement token.
let draft

export const LandingSettings = {
  mounted() {
    const token = this.el.elements["settings[new_yandex_token]"]

    this.capture = (event) => {
      if (event.target === token) return

      const data = new FormData(this.el)
      data.delete(token.name)
      draft = Object.fromEntries(
        Array.from(data)
          .filter(([name]) => name.startsWith("settings["))
          .map(([name, value]) => [name.slice(9, -1), value]),
      )
    }

    this.warnOnUnload = (event) => {
      if (!draft && !token.value) return
      event.preventDefault()
      event.returnValue = ""
    }

    this.el.addEventListener("input", this.capture)
    window.addEventListener("beforeunload", this.warnOnUnload)

    if (draft) this.pushEvent("edit_settings", {settings: draft})
    this.handleEvent("landing-settings-saved", () => {
      draft = undefined
      token.value = ""
    })
  },

  destroyed() {
    this.el.removeEventListener("input", this.capture)
    window.removeEventListener("beforeunload", this.warnOnUnload)
  },
}
