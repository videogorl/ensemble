import type { StatsPeriod } from '../contract'
import { StatsTotals, statsInterval } from '../library/stats'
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

async function rowsFrom(payload: unknown) {
  if (typeof payload !== 'string' || payload.length > 1_200_000) throw incomplete()
  const bytes = Uint8Array.from(atob(payload), char => char.charCodeAt(0))
  const reader = new Blob([bytes]).stream().pipeThrough(new DecompressionStream('deflate')).getReader()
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
  const value = JSON.parse(await new Blob(chunks).text())
  if (Number.isSafeInteger(value?.version) && value.version > 1) return
  if (value?.version !== 1 || !Array.isArray(value.rows) || value.rows.length > 1500) throw incomplete()
  return value.rows
}

export async function listeningStats(confirm: () => Promise<void>, database: Database, period: StatsPeriod) {
  const cleared = await listeningClearedAt(confirm, database)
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
        const day = field(record, 'day')
        const device = field(record, 'deviceID')
        if (typeof day !== 'string' || !/^\d{4}-\d\d-\d\d(?:~[1-9]\d*)?$/.test(day)
          || typeof device !== 'string' || record.recordName !== device + '.' + day) throw incomplete()
        const midnight = Date.parse(day.split('~')[0]) / 1000
        if (!Number.isFinite(midnight)) throw incomplete()
        if (midnight >= end || midnight + 86_400 <= Math.max(start, cleared ?? 0)) continue
        if (seenDays.has(record.recordName) || seenDays.size >= 25_000) throw incomplete()
        seenDays.add(record.recordName)
        const rows = version(record) === 1 ? await rowsFrom(field(record, 'payload')) : undefined
        if (!rows) { partial = true; continue }
        const ids = new Set<string>()
        for (const row of rows) {
          if (row?.origin !== 'ensemble' || typeof row.id !== 'string' || !row.id.startsWith(device + ':')) throw incomplete()
          const at = Number(row.startedAt) + swiftEpoch
          if (!Number.isFinite(row.startedAt) || at < midnight || at >= midnight + 86_400 || ids.has(row.id)
            || !Number.isFinite(row.secondsListened) || row.secondsListened < 0 || typeof row.completed !== 'boolean'
            || typeof row.sourceCompositeKey !== 'string' || typeof row.trackKey !== 'string'
            || typeof row.title !== 'string') throw incomplete()
          ids.add(row.id)
          if (at <= (cleared ?? 0)) continue
          totals.add({
            at, source: row.sourceCompositeKey, track: row.trackKey, title: row.title,
            artist: typeof row.artistName === 'string' ? row.artistName : undefined,
            album: typeof row.albumName === 'string' ? row.albumName : undefined,
            plays: Number(row.completed), seconds: row.secondsListened,
          })
        }
      }
    }
  } catch (error) {
    if (code(error) !== 'ZONE_NOT_FOUND' || pages) throw error
    return totals.snapshot(true)
  }
  if (cleared !== await listeningClearedAt(confirm, database)) throw new Error('Listening history changed. Try again.')
  return totals.snapshot(true, partial)
}
