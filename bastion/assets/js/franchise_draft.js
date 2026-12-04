const storageKey = (id) => `bastion:franchise-draft:${id}`

export function installFranchiseDraftRecovery() {
  window.addEventListener("phx:franchise-draft-discarded", ({detail}) => {
    try {
      sessionStorage.removeItem(storageKey(detail.id))
    } catch {}
  })
}

export const FranchiseDraft = {
  mounted() {
    let token
    try {
      token = sessionStorage.getItem(storageKey(this.el.dataset.draftId))
    } catch {}

    if (token) this.pushEvent("create_recover", {draft_token: token}, () => this.saveDraft())
    else this.saveDraft()
  },

  updated() {
    this.saveDraft()
  },

  saveDraft() {
    const token = this.el.elements.draft_token?.value
    if (!token) return

    try {
      sessionStorage.setItem(storageKey(this.el.dataset.draftId), token)
    } catch {}
  },
}
