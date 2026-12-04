// Turns bastion alerts on this device on and off through the service worker.
const supported = () =>
  "serviceWorker" in navigator && "PushManager" in window && "Notification" in window

const base64ToBytes = (value) => {
  const padded = (value + "=".repeat((4 - (value.length % 4)) % 4)).replace(/-/g, "+").replace(/_/g, "/")
  return Uint8Array.from(atob(padded), (c) => c.charCodeAt(0))
}

const request = (method, body) =>
  fetch("/push/subscriptions", {
    method,
    headers: {
      "content-type": "application/json",
      accept: "application/json",
      "x-csrf-token": document.querySelector("meta[name='csrf-token']").getAttribute("content"),
    },
    body: JSON.stringify(body),
  }).then((response) => {
    if (!response.ok) throw new Error(`HTTP ${response.status}`)
  })

let workerRegistration

export async function registerServiceWorker() {
  if (!("serviceWorker" in navigator)) return null
  workerRegistration ||= navigator.serviceWorker.register("/sw.js").then(() => navigator.serviceWorker.ready).catch(error => {
    workerRegistration = undefined
    throw error
  })
  return workerRegistration
}

export const PushToggle = {
  async mounted() {
    if (!supported()) {
      this.el.disabled = true
      this.render(null, "Браузер не поддерживает уведомления")
      return
    }

    this.el.addEventListener("click", () => this.toggle())
    if (!this.el.dataset.key) {
      this.el.disabled = true
      this.render(null, "Уведомления на сервере не настроены")
      return
    }
    try {
      this.render(await this.subscription())
    } catch {
      this.render(null, "Не удалось проверить подписку")
    }
  },

  async subscription() {
    const registration = await registerServiceWorker()
    return registration.pushManager.getSubscription()
  },

  async toggle() {
    this.el.disabled = true

    let current
    try {
      current = await this.subscription()

      if (current) {
        await request("DELETE", {endpoint: current.endpoint})
        await current.unsubscribe()
        this.render(null)
      } else {
        if ((await Notification.requestPermission()) !== "granted") {
          this.render(null, "Уведомления запрещены в настройках браузера")
          return
        }

        const registration = await registerServiceWorker()
        const subscription = await registration.pushManager.subscribe({
          userVisibleOnly: true,
          applicationServerKey: base64ToBytes(this.el.dataset.key),
        })

        try {
          await request("POST", subscription.toJSON())
        } catch (error) {
          await subscription.unsubscribe()
          throw error
        }
        this.render(subscription)
      }
    } catch {
      this.render(current, "Не удалось изменить подписку. Попробуйте ещё раз.")
    } finally {
      this.el.disabled = false
    }
  },

  render(subscription, problem) {
    const on = Boolean(subscription)
    this.el.classList.toggle("text-primary", on)
    this.el.querySelector("[data-on]").hidden = !on
    this.el.querySelector("[data-off]").hidden = on
    this.el.setAttribute("aria-pressed", String(on))
    const status = this.el.querySelector("[data-push-status]")
    status.textContent = problem || ""
    status.hidden = !problem
    this.el.title =
      problem || (on ? "Уведомления на этом устройстве включены" : "Включить уведомления на этом устройстве")
  },
}
