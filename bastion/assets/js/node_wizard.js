const focusableSelector = "button:not([disabled]), input:not([disabled]), textarea:not([disabled]), select:not([disabled]), a[href], [tabindex]:not([tabindex='-1'])";

export const NodeWizard = {
  mounted() {
    this.returnFocus = document.activeElement;
    this.keepFocus = (event) => {
      if (event.key !== "Tab") return;

      const controls = [...this.el.querySelectorAll(focusableSelector)].filter((element) => element.getClientRects().length);
      if (!controls.length) return;

      const first = controls[0];
      const last = controls[controls.length - 1];
      if (event.shiftKey && document.activeElement === first) {
        event.preventDefault();
        last.focus();
      } else if (!event.shiftKey && document.activeElement === last) {
        event.preventDefault();
        first.focus();
      }
    };
    this.el.addEventListener("keydown", this.keepFocus);
    requestAnimationFrame(() => this.el.querySelector(focusableSelector)?.focus());
  },

  updated() {
    if (!this.el.contains(document.activeElement)) {
      this.el.querySelector(focusableSelector)?.focus();
    }
  },

  destroyed() {
    this.el.removeEventListener("keydown", this.keepFocus);
    if (this.returnFocus?.isConnected) {
      this.returnFocus.focus({preventScroll: true});
    }
  },
};
