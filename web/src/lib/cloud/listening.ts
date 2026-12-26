import type { StatsPeriod } from '../contract'
import { StatsTotals, statsInterval, type Listen } from '../library/stats'
import { code, field, incomplete, lookup, zonePages, type CloudRecord, type Database } from './transport'

const zone = { zoneName: 'EnsembleListening' }
const swiftEpoch = 978307200
const maxBytes = 8_000_000

function version(record: CloudRecord) {
  const value = field(record, 'schemaVersion') ?? 1
  if (!Number.isSafeInteger(value) || Number(value) < 1) throw incomplete()
  return Number(value)
}

export async function listeningClearedAt(confirm: () => Promise<void>, database: Database) {
  try {
    const marker = await lookup(confirm, database, zone, 'cleared-at')
    if (!marker) return
    const timestamp = field(marker, 'clearedAt')
    if (marker.recordType !== 'ListeningCleared' || version(marker) !== 1 || !Number.isFinite(timestamp)) throw incomplete()
    return Number(timestamp) / 1000
  } catch (error) {
    if (code(error) !== 'ZONE_NOT_FOUND') throw error
  }
}

async function rowsFrom(payload: unknown): Promise<Record<string, unknown>[]> {
  if (typeof payload !== 'string' || payload.length > 1_200_000) throw incomplete()
  const bytes = Uint8Array.from(atob(payload), char => char.charCodeAt(0))
  const reader = new Blob([bytes]).stream().pipeThrough(new DecompressionStream('deflate-raw')).getReader()
  const chunks: Uint8Array<ArrayBuffer>[] = []
  let size = 0
  try {
    for (;;) {
      const { value, done } = await reader.read()
      if (done) break
      size += value.byteLength
      if (size > maxBytes) throw incomplete()
      chunks.push(new Uint8Array(value))
    }
  } finally {
    await reader.cancel()
  }
  const json = new TextDecoder('utf-8', { fatal: true }).decode(await new Blob(chunks).arrayBuffer())
  const value = JSON.parse(json)
  if (value?.version !== 1 || !Array.isArray(value.rows) || value.rows.length > 1500) throw incomplete()
  return value.rows
}

async function readDay(record: CloudRecord, start: number, end: number): Promise<Listen[]> {
  const day = field(record, 'day')
  const device = field(record, 'deviceID')
  if (typeof day !== 'string' || !/^\d{4}-\d\d-\d\d(?:~[1-9]\d*)?$/.test(day)
    || typeof device !== 'string' || !device || record.recordName !== device + '.' + day) throw incomplete()
  const date = day.slice(0, 10)
  const midnight = Date.parse(date) / 1000
  if (!Number.isFinite(midnight) || new Date(midnight * 1000).toISOString().slice(0, 10) !== date) throw incomplete()
  if (midnight >= end || midnight + 86_400 <= start) return []
  if (version(record) !== 1) throw incomplete()
  const ids = new Set<string>()
  return (await rowsFrom(field(record, 'payload'))).map(row => {
    if (row?.origin !== 'ensemble' || typeof row.id !== 'string' || !row.id.startsWith(device + ':')) throw incomplete()
    if (typeof row.startedAt !== 'number' || !Number.isFinite(row.startedAt)
      || typeof row.secondsListened !== 'number' || !Number.isFinite(row.secondsListened)
      || row.secondsListened < 0 || typeof row.completed !== 'boolean'
      || typeof row.sourceCompositeKey !== 'string' || typeof row.trackKey !== 'string'
      || typeof row.title !== 'string') throw incomplete()
    const at = row.startedAt + swiftEpoch
    if (at < midnight || at >= midnight + 86_400 || ids.has(row.id)) throw incomplete()
    ids.add(row.id)
    return {
      at, source: row.sourceCompositeKey, track: row.trackKey, title: row.title,
      artist: typeof row.artistName === 'string' ? row.artistName : undefined,
      album: typeof row.albumName === 'string' ? row.albumName : undefined,
      plays: Number(row.completed), seconds: row.secondsListened,
    }
  })
}

export async function listeningStats(confirm: () => Promise<void>, database: Database, period: StatsPeriod,
  readCutoff: () => Promise<number | undefined>) {
  const cleared = await readCutoff()
  const totals = new StatsTotals(period, true, navigator.language)
  const [start, end] = statsInterval(period)
  const seenDays = new Set<string>()
  let partial = false
  let pages = 0
  try {
    for await (const page of zonePages(confirm, database, zone, undefined, ['ListeningDay'])) {
      if (++pages > 500) throw incomplete()
      for (const record of page.records) {
        if (record.deleted || record.recordType !== 'ListeningDay') continue
        if (seenDays.has(record.recordName)) { partial = true; continue }
        if (seenDays.size >= 25_000) throw incomplete()
        seenDays.add(record.recordName)
        const rows = await readDay(record, Math.max(start, cleared ?? 0), end).catch(() => undefined)
        if (!rows) { partial = true; continue }
        for (const row of rows) {
          if (row.at > (cleared ?? 0)) totals.add(row)
        }
      }
    }
  } catch (error) {
    if (code(error) !== 'ZONE_NOT_FOUND' || pages) throw error
  }
  if (cleared !== await readCutoff()) throw new Error('Listening history changed. Try again.')
  return totals.snapshot(true, partial)
}
