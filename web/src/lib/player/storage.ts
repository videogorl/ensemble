import type { QueueEntry, RepeatMode, TrackRow } from '../contract'

const VOLUME_STORAGE_KEY = 'ensemble.player.volume'
const SESSION_STORAGE_KEY = 'ensemble.player.session'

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
): PersistedSession | undefined {
  if (!storage) return undefined
  try {
    const raw = storage.getItem(SESSION_STORAGE_KEY)
    if (!raw) return undefined
    const parsed: unknown = JSON.parse(raw)
    if (typeof parsed !== 'object' || parsed === null) return undefined
    const candidate = parsed as Record<string, unknown>
    const queue = parseEntries(candidate.queue)
    if (!queue) return undefined
    const originalOrder = parseEntries(candidate.originalOrder) ?? queue
    const index = typeof candidate.index === 'number' && Number.isFinite(candidate.index)
      ? Math.trunc(candidate.index)
      : 0
    const position = typeof candidate.position === 'number' && Number.isFinite(candidate.position)
      ? Math.max(0, candidate.position)
      : 0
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

export function savePersistedSession(
  storage: StorageBackend | undefined,
  session: PersistedSession,
): void {
  if (!storage) return
  try {
    if (session.queue.length === 0) {
      storage.removeItem(SESSION_STORAGE_KEY)
      return
    }
    storage.setItem(SESSION_STORAGE_KEY, JSON.stringify(session))
  } catch {
    return
  }
}
