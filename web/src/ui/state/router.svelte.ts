import { tick } from 'svelte'
import { morph } from './morph'

interface HistoryEntry {
  key: string
  depth: number
  nowPlaying: boolean
}

interface Place {
  scroll: number
  focusedLink?: string
}

const placesKey = 'ensemble.places'

const freshEntry = (depth: number): HistoryEntry => ({ key: crypto.randomUUID(), depth, nowPlaying: false })

function decode(segment: string) {
  try {
    return decodeURIComponent(segment)
  } catch {
    return segment
  }
}

export class Router {
  #url = $state.raw(new URL(location.href))
  #entry = $state.raw<HistoryEntry>({
    ...((history.state as HistoryEntry | null) ?? freshEntry(0)),
    nowPlaying: false,
  })
  #places: Record<string, Place> = JSON.parse(sessionStorage.getItem(placesKey) ?? '{}')
  #returnTo?: Place
  #arrivedByLink = false

  readonly segments = $derived(this.#url.pathname.split('/').filter(Boolean).map(decode))
  readonly query = $derived(this.#url.searchParams)

  constructor() {
    history.scrollRestoration = 'manual'
    history.replaceState(this.#entry, '')
    this.#returnTo = this.#places[this.#entry.key]
  }

  get pageKey() {
    return this.#entry.key
  }

  get nowPlayingOpen() {
    return this.#entry.nowPlaying
  }

  get path() {
    return this.#url.pathname
  }

  #rememberPlace() {
    const link = document.activeElement?.closest('main a')
    this.#places[this.#entry.key] = { scroll: scrollY, focusedLink: link?.getAttribute('href') ?? undefined }
  }

  go(href: string, { replace = false } = {}) {
    const url = new URL(href, location.origin)
    if (url.href === this.#url.href) {
      if (this.nowPlayingOpen) this.closeNowPlaying()
      return
    }
    this.#rememberPlace()
    const replacing = replace || this.nowPlayingOpen
    const entry = freshEntry(this.#entry.depth + (replacing ? 0 : 1))
    const arrive = () => {
      history[replacing ? 'replaceState' : 'pushState'](entry, '', url)
      this.#returnTo = undefined
      this.#arrivedByLink = true
      this.#url = url
      this.#entry = entry
      scrollTo(0, 0)
    }
    if (this.nowPlayingOpen) morph(arrive)
    else arrive()
  }

  back(fallback: string) {
    if (this.#entry.depth > 0) history.back()
    else this.go(fallback, { replace: true })
  }

  setQuery(change: Record<string, string | undefined>) {
    const url = new URL(this.#url)
    for (const [name, value] of Object.entries(change)) {
      if (value) url.searchParams.set(name, value)
      else url.searchParams.delete(name)
    }
    history.replaceState(this.#entry, '', url)
    this.#url = url
  }

  openNowPlaying() {
    if (this.nowPlayingOpen) return
    morph(() => {
      const entry = { ...this.#entry, depth: this.#entry.depth + 1, nowPlaying: true }
      history.pushState(entry, '')
      this.#entry = entry
    })
  }

  closeNowPlaying() {
    if (this.nowPlayingOpen) history.back()
  }

  async contentReady() {
    const place = this.#returnTo
    const announceArrival = this.#arrivedByLink
    this.#returnTo = undefined
    this.#arrivedByLink = false
    await tick()
    if (place) {
      scrollTo(0, place.scroll)
      await tick()
      if (!place.focusedLink) return
      const link = document.querySelector<HTMLElement>(`main a[href="${CSS.escape(place.focusedLink)}"]`)
      link?.focus({ preventScroll: true })
    } else if (announceArrival && !document.activeElement?.closest('input, textarea, [data-keeps-focus]')) {
      document.querySelector<HTMLElement>('main h1')?.focus({ preventScroll: true })
    }
  }

  handlePopState = (event: PopStateEvent) => {
    const entry = (event.state as HistoryEntry | null) ?? freshEntry(0)
    const url = new URL(location.href)
    const samePage = entry.key === this.#entry.key
    if (!samePage) {
      this.#rememberPlace()
      this.#returnTo = this.#places[entry.key] ?? { scroll: 0 }
    }
    const arrive = () => {
      this.#url = url
      this.#entry = entry
    }
    if (entry.nowPlaying !== this.nowPlayingOpen) morph(arrive)
    else arrive()
  }

  handlePageHide = () => {
    this.#rememberPlace()
    sessionStorage.setItem(placesKey, JSON.stringify(this.#places))
  }

  followLink = (event: MouseEvent) => {
    if (event.defaultPrevented || event.button !== 0) return
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
    const link = event.target instanceof Element ? event.target.closest('a') : null
    if (!link || link.target || link.origin !== location.origin) return
    event.preventDefault()
    this.go(link.href)
  }
}
