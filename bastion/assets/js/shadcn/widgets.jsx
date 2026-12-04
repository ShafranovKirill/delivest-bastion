import React, {useEffect, useRef, useState} from "react"
import {createRoot} from "react-dom/client"
import {Command, CommandInput, CommandItem, CommandList} from "./ui/command"
import {DropdownMenu, DropdownMenuContent, DropdownMenuItem} from "./ui/dropdown-menu"
import {Toaster, useToastManager} from "./ui/toast"

function CommandPalette({sections, search}) {
  const [query, setQuery] = useState("")
  const [results, setResults] = useState(sections)
  const [status, setStatus] = useState("")

  useEffect(() => {
    const term = query.trim()
    if (!term) {
      setResults(sections)
      setStatus("")
      return
    }

    const request = new AbortController()
    setResults([])
    setStatus("Поиск…")
    const timer = setTimeout(async () => {
      try {
        const matches = await search(term, request.signal)
        if (request.signal.aborted) return
        setResults(matches)
        setStatus(matches.length ? "" : term.length === 1 ?
          "Введите ещё один символ для поиска записей." : "Ничего не найдено.")
      } catch {
        if (!request.signal.aborted) setStatus("Поиск недоступен. Попробуйте ещё раз.")
      }
    }, 150)
    return () => {
      clearTimeout(timer)
      request.abort()
    }
  }, [query, search, sections])

  return (
    <Command label="Поиск по Бастиону" shouldFilter={false} loop>
      <CommandInput
        autoFocus
        value={query}
        onValueChange={setQuery}
        className="bs-command-prime-input"
        placeholder="Раздел, франшиза, сервер или домен"
        aria-label="Раздел, франшиза, сервер или домен"
      />
      <CommandList label="Результаты поиска">
        {results.map(({path, label, group}) =>
          <CommandItem key={path} value={path} asChild
            onSelect={() => location.assign(path)}>
            <a href={path} className="bs-command-option">
              <span>{label}</span>
              {group && <small>{group}</small>}
            </a>
          </CommandItem>
        )}
      </CommandList>
      {status && <p className="bs-command-status" role="status">{status}</p>}
    </Command>
  )
}

export function mountCommand(element, props) {
  const root = createRoot(element)
  root.render(<CommandPalette {...props} />)
  return () => root.unmount()
}

export function mountMenu(element, trigger, actions, close) {
  const root = createRoot(element)
  root.render(
    <DropdownMenu open modal={false} onOpenChange={(open, {reason}) => {
      if (!open) close(reason !== "outside-press" && reason !== "focus-out")
    }}>
      <DropdownMenuContent anchor={trigger} align="end" className={`bs-menu bs-registry-menu${trigger.hasAttribute("data-infrastructure-menu") ? " bs-infra-menu" : ""}`} finalFocus={false}>
        {actions.map(action =>
          <DropdownMenuItem key={action.textContent} disabled={action.disabled} className={action.classList.contains("bs-danger") ? "bs-menu-item bs-danger" : "bs-menu-item"}
            onClick={() => {
              close(true)
              action.click()
            }}>
            {action.textContent.trim()}
          </DropdownMenuItem>
        )}
      </DropdownMenuContent>
    </DropdownMenu>
  )
  return () => root.unmount()
}

function ToastFlashes({flashes}) {
  const {add, close} = useToastManager()
  const visible = useRef(new Map())

  useEffect(() => {
    for (const [key, entry] of visible.current) {
      if (flashes.some(flash => flash.key === key && flash.message === entry.message)) continue
      visible.current.delete(key)
      close(entry.id)
    }
    for (const flash of flashes) {
      if (visible.current.has(flash.key)) continue
      const id = add({
        description: flash.message,
        type: flash.key === "flash-error" ? "error" : "info",
        onClose: () => {
          if (visible.current.get(flash.key)?.id !== id) return
          document.getElementById(flash.key)?.querySelector("button")?.click()
        },
      })
      visible.current.set(flash.key, {id, message: flash.message})
    }
  }, [flashes, add, close])

  return null
}

export function mountToaster(element) {
  const root = createRoot(element)

  return {
    update(flashes) {
      root.render(
        <Toaster timeout={0}>
          <ToastFlashes flashes={flashes} />
        </Toaster>
      )
    },
    destroy() {
      root.unmount()
    },
  }
}
