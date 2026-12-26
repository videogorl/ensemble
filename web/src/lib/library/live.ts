import { PlexError, type PlexServer } from './plex'
import { sourceServerKey } from './source'

export interface ItemChange {
  id: string
  kind: 'artists' | 'albums' | 'tracks'
  deleted: boolean
}

export interface Changes {
  sections: Map<string, Map<string, ItemChange> | null>
  playlists: Set<string>
}

const pending = (): Changes => ({ sections: new Map(), playlists: new Set() })
const hasChanges = ({ sections, playlists }: Changes) => sections.size > 0 || playlists.size > 0
const kinds = { 8: 'artists', 9: 'albums', 10: 'tracks' } as const
const maxFrameSize = 128_000
const positiveID = (value: unknown) => (typeof value === 'string' || typeof value === 'number') && /^[1-9]\d*$/.test(String(value))
  ? String(value) : undefined

function markPlaylist(playlists: Set<string>, id: string) {
  if (playlists.has('*')) return
  playlists.add(id)
  if (id === '*' || playlists.size > 64) {
    playlists.clear()
    playlists.add('*')
  }
}

function markItem(sections: Changes['sections'], section: string, change: ItemChange) {
  const items = sections.get(section)
  if (items === null) return
  const next = (items ?? new Map()).set(change.kind + ':' + change.id, change)
  sections.set(section, next.size > 500 ? null : next)
}

export function collectChanges(data: string, changes: Changes, sections: ReadonlySet<string>, event?: string) {
  if (data.length > maxFrameSize) return false
  let notification
  try {
    const payload = JSON.parse(data)
    notification = payload?.NotificationContainer ?? payload
  } catch { return false }
  const type = event || notification?.type
  if (type === 'reachability') {
    return Array.isArray(notification?.ReachabilityNotification)
      && notification.ReachabilityNotification.some((row: { reachability?: boolean } | null) => row?.reachability === false)
  }
  if (type === 'activity' && Array.isArray(notification?.ActivityNotification)) {
    for (const activity of notification.ActivityNotification) {
      const detail = activity?.Activity
      const section = positiveID(detail?.Context?.librarySectionID ?? detail?.librarySectionID)
      if (activity?.event === 'ended' && typeof detail?.type === 'string' && /library\.(refresh|update)/.test(detail.type)
        && section && sections.has(section)) changes.sections.set(section, null)
    }
  }
  if (type !== 'timeline' || !Array.isArray(notification?.TimelineEntry)) return false
  for (const entry of notification.TimelineEntry) {
    if (![0, 5, 9].includes(entry?.state)) continue
    const id = positiveID(entry.itemID)
    if (!id) continue
    if (entry.type === 15) {
      markPlaylist(changes.playlists, id)
      continue
    }
    const section = positiveID(entry.sectionID)
    const kind = typeof entry.type === 'number' && Object.hasOwn(kinds, entry.type)
      ? kinds[entry.type as keyof typeof kinds] : undefined
    if (!section || !sections.has(section) || !kind) continue
    markItem(changes.sections, section, { id, kind, deleted: entry.state === 9 })
  }
  return false
}

async function readEvents(body: ReadableStream<Uint8Array>, visit: (event: string, data: string) => void) {
  const reader = body.getReader()
  const decoder = new TextDecoder()
  let line = ''
  let afterCR = false
  let size = 0
  let event = ''
  let data: string[] = []
  const append = (part: string) => {
    size += part.length
    if (size > maxFrameSize) throw new Error('Plex sent an oversized notification.')
    line += part
  }
  try {
    for (;;) {
      const { value: bytes, done } = await reader.read()
      if (done) break
      const value = decoder.decode(bytes, { stream: true })
      let start = 0
      for (const end of value.matchAll(/[\r\n]/g)) {
        const at = end.index
        const skip = afterCR && at === start && end[0] === '\n'
        afterCR = end[0] === '\r'
        if (!skip) {
          append(value.slice(start, at))
          if (!line) {
            if (data.length) visit(event, data.join('\n'))
            event = ''
            data = []
            size = 0
          } else {
            if (++size > maxFrameSize) throw new Error('Plex sent an oversized notification.')
            const colon = line.indexOf(':')
            const field = colon < 0 ? line : line.slice(0, colon)
            const rest = colon < 0 ? '' : line.slice(colon + 1).replace(/^ /, '')
            if (field === 'event') event = rest
            else if (field === 'data') data.push(rest)
          }
          line = ''
        }
        start = at + 1
      }
      if (start < value.length) {
        afterCR = false
        append(value.slice(start))
      }
    }
  } finally {
    await reader.cancel().catch(() => {})
  }
}

const refreshRetries = 6

function merge(into: Changes, from: Changes) {
  for (const [section, items] of from.sections) {
    if (!items) into.sections.set(section, null)
    else for (const item of items.values()) markItem(into.sections, section, item)
  }
  for (const id of from.playlists) markPlaylist(into.playlists, id)
}

function waitForRetry(changes: Changes, failed: Changes) {
  const waiting = pending()
  for (const [section, items] of changes.sections) {
    if (!failed.sections.has(section)) continue
    waiting.sections.set(section, items)
    changes.sections.delete(section)
  }
  if (failed.playlists.size) {
    waiting.playlists = new Set(changes.playlists)
    changes.playlists.clear()
  }
  merge(failed, waiting)
}

export function retryDelay(failures: number) {
  return Math.min(60_000, 1000 * 2 ** Math.min(failures, 6))
}

type Server = Pick<PlexServer, 'origin' | 'notifications'>
interface Target {
  server: Server
  origin?: string
  sections: ReadonlySet<string>
}

interface Subscription {
  target: Target
  dirty: Changes
  controller?: AbortController
  reconnect?: ReturnType<typeof setTimeout>
  drain?: ReturnType<typeof setTimeout>
  retry?: ReturnType<typeof setTimeout>
  failed: Changes
  working?: boolean
  opened?: boolean
  missed?: boolean
  denied?: boolean
  failures: number
  refreshFailures: number
}

export class LiveUpdates {
  private readonly subscriptions = new Map<string, Subscription>()
  private readonly apply: (key: string, changes: Changes, signal: AbortSignal) => Promise<void>

  constructor(apply: (key: string, changes: Changes, signal: AbortSignal) => Promise<void>) {
    this.apply = apply
  }

  follow(targets: ReadonlyMap<string, Target>, visible = true) {
    for (const [key, watch] of this.subscriptions) {
      const target = targets.get(key)
      if (target) continue
      this.stop(watch)
      this.subscriptions.delete(key)
    }
    for (const [key, target] of targets) {
      let watch = this.subscriptions.get(key)
      if (!watch) {
        watch = { target, dirty: pending(), failed: pending(), failures: 0, refreshFailures: 0 }
        this.subscriptions.set(key, watch)
      } else {
        if (target.server !== watch.target.server || target.origin !== watch.target.origin) {
          this.stop(watch)
          watch.denied = false
          watch.failures = 0
        }
        watch.target = target
        for (const { sections } of [watch.dirty, watch.failed]) {
          for (const section of sections.keys()) if (!target.sections.has(section)) sections.delete(section)
        }
      }
      if (!visible || !target.origin) this.stop(watch)
      else if (!watch.controller) {
        watch.controller = new AbortController()
        this.catchUp(watch)
        this.requeue(key, watch)
        if (!watch.denied) void this.connect(key, watch, watch.controller.signal)
      }
    }
  }

  private stop(watch: Subscription) {
    if (!watch.controller) return
    watch.missed ||= watch.opened
    watch.controller.abort()
    watch.controller = undefined
    clearTimeout(watch.reconnect)
    clearTimeout(watch.drain)
    clearTimeout(watch.retry)
    watch.drain = undefined
    watch.retry = undefined
  }

  private catchUp(watch: Subscription) {
    if (!watch.missed) return
    watch.missed = false
    watch.refreshFailures = 0
    for (const section of watch.target.sections) watch.dirty.sections.set(section, null)
    markPlaylist(watch.dirty.playlists, '*')
  }

  private async connect(key: string, watch: Subscription, signal: AbortSignal) {
    if (signal.aborted) return
    const attempt = new AbortController()
    const opening = setTimeout(() => attempt.abort(), 15_000)
    const linked = AbortSignal.any([signal, attempt.signal])
    let openedAt: number | undefined
    try {
      const response = await watch.target.server.notifications(linked)
      clearTimeout(opening)
      if (!response.body || !/^text\/event-stream(?:\s*;|$)/i.test(response.headers.get('Content-Type') ?? '')) {
        throw new Error('Plex didn’t return a notification stream.')
      }
      linked.throwIfAborted()
      openedAt = Date.now()
      watch.opened = true
      this.catchUp(watch)
      this.schedule(key, watch)
      await readEvents(response.body, (event, data) => {
        if (linked.aborted) return
        if (collectChanges(data, watch.dirty, watch.target.sections, event)) attempt.abort()
        this.schedule(key, watch)
      })
    } catch (error) {
      if (!signal.aborted && error instanceof PlexError && [401, 403, 404, 405, 501].includes(error.status)) watch.denied = true
    } finally {
      clearTimeout(opening)
      attempt.abort()
      if (!signal.aborted && !watch.denied) {
        watch.missed ||= openedAt !== undefined
        if (openedAt !== undefined && Date.now() - openedAt >= 30_000) watch.failures = 0
        watch.reconnect = setTimeout(() => { void this.connect(key, watch, signal) }, retryDelay(watch.failures++))
      }
    }
  }

  private schedule(key: string, watch: Subscription) {
    const signal = watch.controller?.signal
    if (!signal || watch.working || watch.drain || !hasChanges(watch.dirty)) return
    watch.drain = setTimeout(() => {
      watch.drain = undefined
      const changes = watch.dirty
      watch.dirty = pending()
      waitForRetry(changes, watch.failed)
      if (!hasChanges(changes)) return
      watch.working = true
      void this.apply(key, changes, signal).catch(() => {}).finally(() => {
        watch.working = false
        if (this.subscriptions.get(key) !== watch) return
        for (const section of changes.sections.keys()) {
          if (!watch.target.sections.has(section)) changes.sections.delete(section)
        }
        merge(watch.failed, changes)
        if (hasChanges(watch.failed)) this.retryLater(key, watch)
        else watch.refreshFailures = 0
        this.schedule(key, watch)
      })
    }, 750)
  }

  private retryLater(key: string, watch: Subscription) {
    if (!watch.controller || watch.retry) return
    if (watch.refreshFailures === refreshRetries) {
      watch.failed = pending()
      watch.refreshFailures = 0
      watch.missed = true
      return
    }
    watch.retry = setTimeout(() => this.requeue(key, watch), retryDelay(watch.refreshFailures++))
  }

  private requeue(key: string, watch: Subscription) {
    clearTimeout(watch.retry)
    watch.retry = undefined
    merge(watch.dirty, watch.failed)
    watch.failed = pending()
    this.schedule(key, watch)
  }
}

export function liveTargets(
  sources: Iterable<{ key: string; enabled: boolean }>,
  serverFor: (key: string) => Server | undefined,
) {
  const targets = new Map<string, { server: Server; origin?: string; sections: Set<string> }>()
  for (const source of sources) {
    const key = sourceServerKey(source.key)
    const section = source.key.split(':')[3]
    if (!key || !section || !source.enabled) continue
    const target = targets.get(key)
    if (target) target.sections.add(section)
    else {
      const server = serverFor(key)
      if (server) targets.set(key, { server, origin: server.origin, sections: new Set([section]) })
    }
  }
  return targets
}
