import type { QueueEntry, RepeatMode, TrackRow } from '../contract'
import { plexServerKey } from '../library/source'

const VOLUME_STORAGE_KEY = 'ensemble.player.volume'
const SESSION_STORAGE_KEY = 'ensemble.player.session'
const POSITION_STORAGE_KEY = 'ensemble.player.position'
const PERSISTED_PLAYED_ENTRIES = 50
const PERSISTED_UPCOMING_ENTRIES = 500

export interface StorageBackend {
  getItem(key: string): string | null
  setItem(key: string, value: string): void
  removeItem(key: string): void
}

export interface PersistedSession {
  queue: QueueEntry[]
  hasUserQueueEdits: boolean
  index: number
  repeat: RepeatMode
  shuffled: boolean
  originalOrder: QueueEntry[]
}

export function defaultStorage(): StorageBackend | undefined {
  try {
    return globalThis.localStorage
  } catch {
    return undefined
  }
}

export function readPlayerPreference(storage: StorageBackend | undefined, name: string) {
  try { return storage?.getItem('ensemble.player.' + name) } catch {}
}

export function savePlayerPreference(storage: StorageBackend | undefined, name: string, value: string) {
  try { storage?.setItem('ensemble.player.' + name, value) } catch {}
}

export function clampVolume(volume: number): number {
  if (!Number.isFinite(volume)) return 1
  return Math.min(1, Math.max(0, volume))
}

function isRepeatMode(value: unknown): value is RepeatMode {
  return value === 'off' || value === 'all' || value === 'one'
}

function isTrackRow(value: unknown): value is TrackRow {
  if (typeof value !== 'object' || value === null) return false
  const candidate = value as Record<string, unknown>
  return typeof candidate.id === 'string'
    && typeof candidate.title === 'string'
    && typeof candidate.discNumber === 'number'
    && typeof candidate.trackNumber === 'number'
    && typeof candidate.durationSeconds === 'number'
    && typeof candidate.favorite === 'boolean'
    && typeof candidate.playCount === 'number'
}

function isQueueEntry(value: unknown): value is QueueEntry {
  if (typeof value !== 'object' || value === null) return false
  const candidate = value as Record<string, unknown>
  return typeof candidate.entryID === 'string' && isTrackRow(candidate.track)
}

function parseEntries(value: unknown): QueueEntry[] | undefined {
  if (!Array.isArray(value) || !value.every(isQueueEntry)) return undefined
  return value
}

function entriesInOrder(queue: QueueEntry[], orderedIDs: unknown[]): QueueEntry[] {
  const byID = new Map<unknown, QueueEntry>(queue.map(entry => [entry.entryID, entry]))
  return orderedIDs.flatMap(id => byID.get(id) ?? [])
}

export function loadPersistedVolume(storage: StorageBackend | undefined): number {
  if (!storage) return 1
  try {
    const raw = storage.getItem(VOLUME_STORAGE_KEY)
    if (raw === null) return 1
    return clampVolume(Number(raw))
  } catch {
    return 1
  }
}

export function savePersistedVolume(storage: StorageBackend | undefined, volume: number): void {
  if (!storage) return
  try {
    storage.setItem(VOLUME_STORAGE_KEY, String(clampVolume(volume)))
  } catch {
    return
  }
}

export function loadPersistedSession(
  storage: StorageBackend | undefined,
  scope = '',
): PersistedSession | undefined {
  if (!storage) return undefined
  try {
    const raw = storage.getItem(SESSION_STORAGE_KEY + scope)
    if (!raw) return undefined
    const parsed: unknown = JSON.parse(raw)
    if (typeof parsed !== 'object' || parsed === null) return undefined
    const candidate = parsed as Record<string, unknown>
    const queue = parseEntries(candidate.queue)
    if (!queue) return undefined
    const omitted = parseEntries(candidate.omitted) ?? []
    const originalOrder = Array.isArray(candidate.originalOrderIDs)
      ? entriesInOrder([...omitted, ...queue], candidate.originalOrderIDs)
      : queue
    const index = typeof candidate.index === 'number' && Number.isFinite(candidate.index)
      ? Math.trunc(candidate.index)
      : 0
    const repeat = isRepeatMode(candidate.repeat) ? candidate.repeat : 'off'
    const shuffled = typeof candidate.shuffled === 'boolean' ? candidate.shuffled : false
    return {
      queue,
      hasUserQueueEdits: candidate.hasUserQueueEdits === true,
      index,
      repeat,
      shuffled,
      originalOrder,
    }
  } catch {
    return undefined
  }
}

export function forgetLegacyQueue(storage: StorageBackend, accountID: string) {
  storage.removeItem(SESSION_STORAGE_KEY + '.' + accountID)
  storage.removeItem(POSITION_STORAGE_KEY + '.' + accountID)
}

export function migrateLegacyQueue(storage: StorageBackend | undefined, account: string | undefined) {
  if (!storage || !account) return
  try {
    if (storage.getItem(SESSION_STORAGE_KEY) !== null) return
    const scope = '.' + account
    const session = loadPersistedSession(storage, scope)
    if (!session) return
    const current = session.queue[session.index]
    const position = current ? loadPersistedPosition(storage, current.entryID, scope) : 0
    const queue = session.queue.map(entry => {
      try {
        const [serverID, path] = JSON.parse(entry.track.artwork ?? 'null') as [string, string]
        const artwork = JSON.stringify([plexServerKey(account, serverID), path])
        return { ...entry, track: { ...entry.track, artwork } }
      } catch {
        return entry
      }
    })
    savePersistedSession(storage, { ...session, queue, position })
  } catch {}
}

export function loadPersistedPosition(storage: StorageBackend | undefined, entryID: string, scope = ''): number {
  try {
    const raw = storage?.getItem(POSITION_STORAGE_KEY + scope)
    if (!raw) return 0
    const parsed: unknown = JSON.parse(raw)
    if (typeof parsed !== 'object' || parsed === null) return 0
    const saved = parsed as Record<string, unknown>
    return saved.entryID === entryID && typeof saved.position === 'number' && Number.isFinite(saved.position)
      ? Math.max(0, saved.position)
      : 0
  } catch {
    return 0
  }
}

export function savePersistedPosition(
  storage: StorageBackend | undefined,
  entryID: string,
  position: number,
  scope = '',
): void {
  try {
    storage?.setItem(POSITION_STORAGE_KEY + scope, JSON.stringify({ entryID, position }))
  } catch {
    return
  }
}

export function savePersistedSession(
  storage: StorageBackend | undefined,
  session: PersistedSession & { position: number },
  scope = '',
): void {
  if (!storage) return
  try {
    if (session.queue.length === 0) {
      storage.setItem(SESSION_STORAGE_KEY + scope, JSON.stringify({
        queue: [], hasUserQueueEdits: false, index: -1, repeat: session.repeat, shuffled: session.shuffled,
      }))
      storage.removeItem(POSITION_STORAGE_KEY + scope)
      return
    }
    const start = Math.max(0, session.index - PERSISTED_PLAYED_ENTRIES)
    const queue = session.queue.slice(start, session.index + PERSISTED_UPCOMING_ENTRIES)
    const keptIDs = new Set(queue.map(entry => entry.entryID))
    const visibleIDs = new Set(session.queue.map(entry => entry.entryID))
    const omitted = session.originalOrder.filter(entry => !visibleIDs.has(entry.entryID))
      .slice(0, Math.max(0, session.index + PERSISTED_UPCOMING_ENTRIES - start - queue.length))
    for (const entry of omitted) keptIDs.add(entry.entryID)
    storage.setItem(SESSION_STORAGE_KEY + scope, JSON.stringify({
      queue,
      hasUserQueueEdits: session.hasUserQueueEdits,
      index: session.index - start,
      repeat: session.repeat,
      shuffled: session.shuffled,
      originalOrderIDs: session.originalOrder.map(entry => entry.entryID).filter(id => keptIDs.has(id)),
      ...(omitted.length ? { omitted } : {}),
    }))
    const current = session.queue[session.index]
    if (current) savePersistedPosition(storage, current.entryID, session.position, scope)
  } catch {
    return
  }
}
