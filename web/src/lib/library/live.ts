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
const kinds = { 8: 'artists', 9: 'albums', 10: 'tracks' } as const
const positiveID = (value: unknown) => (typeof value === 'string' || typeof value === 'number') && /^[1-9]\d*$/.test(String(value))
  ? String(value) : undefined

export function collectChanges(data: unknown, changes: Changes, sections: ReadonlySet<string>) {
  if (typeof data !== 'string' || data.length > 128_000) return false
  let notification
  try { notification = JSON.parse(data)?.NotificationContainer } catch { return false }
  if (notification?.type === 'reachability') {
    return Array.isArray(notification.ReachabilityNotification)
      && notification.ReachabilityNotification.some((row: { reachability?: boolean } | null) => row?.reachability === false)
  }
  if (notification?.type === 'activity' && Array.isArray(notification.ActivityNotification)) {
    for (const activity of notification.ActivityNotification) {
      const detail = activity?.Activity
      const section = positiveID(detail?.Context?.librarySectionID ?? detail?.librarySectionID)
      if (activity?.event === 'ended' && typeof detail?.type === 'string' && /library\.(refresh|update)/.test(detail.type)
        && section && sections.has(section)) changes.sections.set(section, null)
    }
  }
  if (notification?.type !== 'timeline' || !Array.isArray(notification.TimelineEntry)) return false
  for (const entry of notification.TimelineEntry) {
    if (![0, 5, 9].includes(entry?.state)) continue
    const id = positiveID(entry.itemID)
    if (!id) continue
    if (entry.type === 15) {
      if (changes.playlists.size < 64) changes.playlists.add(id)
      else { changes.playlists.clear(); changes.playlists.add('*') }
      continue
    }
    const section = positiveID(entry.sectionID)
    const kind = typeof entry.type === 'number' && Object.hasOwn(kinds, entry.type)
      ? kinds[entry.type as keyof typeof kinds] : undefined
    if (!section || !sections.has(section) || !kind) continue
    const items = changes.sections.get(section)
    if (items === null) continue
    if (items && items.size >= 40) changes.sections.set(section, null)
    else {
      const change = { id, kind, deleted: entry.state === 9 }
      changes.sections.set(section, (items ?? new Map()).set(kind + ':' + id, change))
    }
  }
  return false
}

export function retryDelay(failures: number) {
  return Math.min(60_000, 1000 * 2 ** Math.min(failures, 6))
}

interface Target {
  url: string
  sections: ReadonlySet<string>
}

interface Socket {
  target: Target
  controller: AbortController
  failures: number
  changes: Changes
  ws?: WebSocket
  reconnect?: ReturnType<typeof setTimeout>
  debounce?: ReturnType<typeof setTimeout>
  working?: boolean
}

export class LiveUpdates {
  private readonly sockets = new Map<string, Socket>()
  private readonly apply: (key: string, changes: Changes, signal: AbortSignal) => Promise<void>

  constructor(apply: (key: string, changes: Changes, signal: AbortSignal) => Promise<void>) {
    this.apply = apply
  }

  follow(targets: ReadonlyMap<string, Target>) {
    for (const [key, socket] of this.sockets) {
      if (targets.get(key)?.url === socket.target.url) continue
      this.sockets.delete(key)
      socket.controller.abort()
      clearTimeout(socket.reconnect)
      clearTimeout(socket.debounce)
      socket.ws?.close()
    }
    for (const [key, target] of targets) {
      const current = this.sockets.get(key)
      if (current) { current.target = target; continue }
      const socket: Socket = { target, controller: new AbortController(), failures: 0, changes: pending() }
      this.sockets.set(key, socket)
      this.connect(key, socket)
    }
  }

  private connect(key: string, socket: Socket) {
    const { signal } = socket.controller
    if (signal.aborted) return
    let ws: WebSocket
    let openedAt = Infinity
    const retry = () => {
      if (signal.aborted) return
      if (Date.now() - openedAt >= 30_000) socket.failures = 0
      socket.reconnect = setTimeout(() => this.connect(key, socket), retryDelay(socket.failures++))
    }
    try { ws = new WebSocket(socket.target.url) } catch { retry(); return }
    socket.ws = ws
    ws.onopen = () => { openedAt = Date.now() }
    ws.onclose = retry
    ws.onerror = () => ws.close()
    ws.onmessage = event => {
      if (signal.aborted || socket.ws !== ws) return
      if (collectChanges(event.data, socket.changes, socket.target.sections)) ws.close()
      this.schedule(key, socket)
    }
  }

  private schedule(key: string, socket: Socket) {
    const { signal } = socket.controller
    if (signal.aborted || socket.working || socket.debounce || (!socket.changes.sections.size && !socket.changes.playlists.size)) return
    socket.debounce = setTimeout(() => {
      socket.debounce = undefined
      const changes = socket.changes
      socket.changes = pending()
      socket.working = true
      void this.apply(key, changes, signal).catch(() => {}).finally(() => {
        socket.working = false
        this.schedule(key, socket)
      })
    }, 750)
  }
}

export function liveTargets(
  sources: Iterable<{ key: string; enabled: boolean }>,
  url: (key: string) => string | undefined,
) {
  const targets = new Map<string, { url: string; sections: Set<string> }>()
  for (const source of sources) {
    const key = sourceServerKey(source.key)
    const section = source.key.split(':')[3]
    if (!key || !section || !source.enabled) continue
    const target = targets.get(key)
    if (target) target.sections.add(section)
    else {
      const address = url(key)
      if (address) targets.set(key, { url: address, sections: new Set([section]) })
    }
  }
  return targets
}
