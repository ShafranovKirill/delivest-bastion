const initialLinks = new WeakMap()

function linksFor(panel) {
  if (!initialLinks.has(panel)) {
    initialLinks.set(panel, [...panel.querySelectorAll("[data-command-section]")])
  }
  return initialLinks.get(panel)
}

function resetFallback(panel) {
  panel.querySelector("#command-results").replaceChildren(...linksFor(panel))
  panel.querySelector("#command-status").hidden = true
}

async function search(panel, term, signal) {
  const url = new URL(panel.dataset.searchUrl, location.origin)
  url.searchParams.set("q", term)
  const response = await fetch(url, {signal, headers: {accept: "application/json"}})
  if (response.redirected) {
    location.assign(response.url)
    return []
  }
  if (!response.ok) throw new Error("Search failed")
  return (await response.json()).results
}

export function enhanceCommand(dialog) {
  const fallback = dialog.querySelector("[data-search-url]")
  const input = fallback.querySelector("#command-query")
  const sections = linksFor(fallback).map(link =>
    ({label: link.textContent.trim(), path: link.getAttribute("href"), group: ""}))

  import(fallback.dataset.widgetsUrl).then(({mountCommand}) => {
    if (!dialog.open || input.value || document.activeElement !== input) return
    const widget = dialog.querySelector("#command-widget")
    fallback.hidden = true
    const unmount = mountCommand(widget, {sections, search: (term, signal) => search(fallback, term, signal)})
    dialog.addEventListener("close", () => {
      unmount()
      fallback.hidden = false
    }, {once: true})
  }).catch(() => {})
}

// The initial links are server-rendered. Search runs only when the palette is used.
export function installCommand() {
  let timer
  let request
  let activeDialog

  document.addEventListener("input", event => {
    if (event.target.id !== "command-query") return
    clearTimeout(timer)
    request?.abort()

    const input = event.target
    const panel = input.closest("[data-search-url]")
    activeDialog = panel.closest("dialog")
    const status = panel.querySelector("#command-status")
    const term = input.value.trim()
    if (!term) {
      resetFallback(panel)
      return
    }
    linksFor(panel)
    const results = panel.querySelector("#command-results")
    results.replaceChildren()
    status.hidden = false
    status.textContent = "Поиск…"

    timer = setTimeout(async () => {
      const current = new AbortController()
      request = current
      try {
        const matches = await search(panel, term, current.signal)
        if (current.signal.aborted || !panel.isConnected) return

        for (const match of matches) {
          const link = document.createElement("a")
          const group = document.createElement("small")
          link.href = match.path
          link.className = "bs-command-option"
          link.textContent = match.label
          group.textContent = match.group
          link.append(group)
          results.append(link)
        }
        status.hidden = matches.length > 0
        status.textContent = term.length === 1 ? "Введите ещё один символ для поиска записей." : "Ничего не найдено."
      } catch (error) {
        if (!current.signal.aborted) status.textContent = "Поиск недоступен. Попробуйте ещё раз."
      }
    }, 150)
  })

  document.addEventListener("close", event => {
    if (event.target !== activeDialog) return
    clearTimeout(timer)
    request?.abort()
    const input = event.target.querySelector("#command-query")
    input.value = ""
    resetFallback(input.closest("[data-search-url]"))
  }, true)

  document.addEventListener("keydown", event => {
    const dialog = event.target.closest("#bastion-command")
    if (!dialog || event.target.closest("[cmdk-root]")) return
    const input = dialog.querySelector("#command-query")
    const choices = [...dialog.querySelectorAll("#command-results a")]
    if (!choices.length) return

    const index = choices.indexOf(event.target)
    if (event.key === "ArrowDown") {
      event.preventDefault()
      choices[(index + 1) % choices.length].focus()
    } else if (event.key === "ArrowUp") {
      event.preventDefault()
      if (index === 0) input.focus()
      else choices[index < 0 ? choices.length - 1 : index - 1].focus()
    } else if (event.key === "Enter" && event.target === input) {
      event.preventDefault()
      choices[0].click()
    }
  })
}
