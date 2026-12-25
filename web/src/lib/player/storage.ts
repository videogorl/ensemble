import type { QueueEntry, RepeatMode, TrackRow } from '../contract'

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
  index: number
  position: number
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
    const originalOrder = Array.isArray(candidate.originalOrderIDs)
      ? entriesInOrder(queue, candidate.originalOrderIDs)
      : queue
    const index = typeof candidate.index === 'number' && Number.isFinite(candidate.index)
      ? Math.trunc(candidate.index)
      : 0
    const storedPosition = Number(storage.getItem(POSITION_STORAGE_KEY + scope))
    const position = Number.isFinite(storedPosition) ? Math.max(0, storedPosition) : 0
    const repeat = isRepeatMode(candidate.repeat) ? candidate.repeat : 'off'
    const shuffled = typeof candidate.shuffled === 'boolean' ? candidate.shuffled : false
    return {
      queue,
      index,
      position,
      repeat,
      shuffled,
      originalOrder,
    }
  } catch {
    return undefined
  }
}

export function savePersistedPosition(storage: StorageBackend | undefined, position: number, scope = ''): void {
  try {
    storage?.setItem(POSITION_STORAGE_KEY + scope, String(position))
  } catch {
    return
  }
}

export function savePersistedSession(
  storage: StorageBackend | undefined,
  session: PersistedSession,
  scope = '',
): void {
  if (!storage) return
  try {
    if (session.queue.length === 0) {
      storage.removeItem(SESSION_STORAGE_KEY + scope)
      storage.removeItem(POSITION_STORAGE_KEY + scope)
      return
    }
    const start = Math.max(0, session.index - PERSISTED_PLAYED_ENTRIES)
    const queue = session.queue.slice(start, session.index + PERSISTED_UPCOMING_ENTRIES)
    const keptIDs = new Set(queue.map(entry => entry.entryID))
    storage.setItem(SESSION_STORAGE_KEY + scope, JSON.stringify({
      queue,
      index: session.index - start,
      repeat: session.repeat,
      shuffled: session.shuffled,
      originalOrderIDs: session.originalOrder.map(entry => entry.entryID).filter(id => keptIDs.has(id)),
    }))
    savePersistedPosition(storage, session.position, scope)
  } catch {
    return
  }
}
