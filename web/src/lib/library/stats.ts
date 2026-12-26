import type { Cloud, Library, StatsEntry, StatsKind, StatsPeriod, StatsRange, StatsSnapshot } from '../contract'

export const statsRanges: Record<StatsRange, string> = {
  week: 'Week', month: 'Month', sixMonths: '6 Months', year: 'Year', allTime: 'All Time',
}

export interface Listen {
  at: number
  track?: string
  source: string
  title?: string
  artist?: string
  album?: string
  plays: number
  seconds?: number
}

const unix = (date: Date) => date.getTime() / 1000
const current = () => new Date()
const maxEntries = 100_000

export async function plexStatsWithCutoff(cloud: Pick<Cloud, 'state' | 'listeningClearedAt'>,
  library: Pick<Library, 'plexStats'>, periods: StatsPeriod[], source?: string) {
  const scope = cloud.state.scope
  const cloudReady = cloud.state.phase === 'signedIn' || cloud.state.phase === 'paused'
  const cleared = cloudReady ? await cloud.listeningClearedAt() : undefined
  const results = await library.plexStats(periods, source, cleared)
  if (scope !== cloud.state.scope) throw new Error('The iCloud account changed.')
  const latest = cloudReady ? await cloud.listeningClearedAt() : undefined
  if (scope !== cloud.state.scope || cleared !== latest) throw new Error('Listening history changed. Try again.')
  return results
}

export function statsInterval({ range, offset }: StatsPeriod, now = current()) {
  const year = now.getFullYear()
  const month = now.getMonth()
  const day = now.getDate()
  switch (range) {
    case 'week': return [unix(new Date(year, month, day - 6 + offset * 7)), unix(new Date(year, month, day + 1 + offset * 7))]
    case 'month': return [unix(new Date(year, month + offset, 1)), unix(new Date(year, month + offset + 1, 1))]
    case 'sixMonths': return [unix(new Date(year, month - 5 + offset * 6, 1)), unix(new Date(year, month + 1 + offset * 6, 1))]
    case 'year': return [unix(new Date(year + offset, 0, 1)), unix(new Date(year + offset + 1, 0, 1))]
    case 'allTime': return [0, unix(new Date(year + 1, 0, 1))]
  }
}

function bucketFor(at: number, range: StatsRange) {
  const date = new Date(at * 1000)
  const year = date.getFullYear()
  const month = date.getMonth()
  const day = date.getDate()
  if (range === 'allTime') return unix(new Date(year, 0, 1))
  if (range === 'year') return unix(new Date(year, month, 1))
  if (range === 'sixMonths') return unix(new Date(year, month, day - (date.getDay() + 6) % 7))
  return unix(new Date(year, month, day))
}

const normalize = (value: string, locale: string) =>
  value.normalize('NFD').replace(/\p{M}/gu, '').toLocaleLowerCase(locale)

export class StatsTotals {
  private readonly entries: Record<StatsKind, Map<string, StatsEntry>> = {
    artists: new Map(), songs: new Map(), albums: new Map(),
  }
  private readonly buckets = new Map<number, number>()
  private readonly interval: number[]
  private readonly period: StatsPeriod
  private readonly measured: boolean
  private readonly locale: string
  private plays = 0
  private seconds = 0

  constructor(period: StatsPeriod, measured: boolean, locale = 'en', now = current()) {
    this.period = period
    this.measured = measured
    this.locale = locale
    this.interval = statsInterval(period, now)
    const [start, end] = this.interval
    const first = period.range === 'allTime' ? unix(new Date(now.getFullYear() - 4, 0, 1)) : start
    for (let at = first; at < end;) {
      const bucket = bucketFor(at, period.range)
      this.buckets.set(bucket, 0)
      const date = new Date(bucket * 1000)
      if (period.range === 'allTime') date.setFullYear(date.getFullYear() + 1)
      else if (period.range === 'year') date.setMonth(date.getMonth() + 1)
      else date.setDate(date.getDate() + (period.range === 'sixMonths' ? 7 : 1))
      at = unix(date)
    }
  }

  add(listen: Listen) {
    const [start, end] = this.interval
    if (listen.at < start || listen.at >= end) return
    this.plays += listen.plays
    this.seconds += listen.seconds ?? 0
    const bucket = bucketFor(listen.at, this.period.range)
    this.buckets.set(bucket, (this.buckets.get(bucket) ?? 0) + (this.measured ? listen.seconds ?? 0 : listen.plays))
    const artist = listen.artist?.trim()
    const album = listen.album?.trim()
    const song = listen.title?.trim()
    const key = (...parts: string[]) => JSON.stringify(parts.map(value => normalize(value, this.locale)))
    if (artist) this.addEntry('artists', key(artist), artist, undefined, listen)
    if (album) this.addEntry('albums', key(album, artist ?? ''), album, artist, listen)
    if (song) this.addEntry('songs', key(song, artist ?? '', album ?? ''), song, artist, listen)
  }

  private addEntry(kind: StatsKind, id: string, title: string, subtitle: string | undefined, listen: Listen) {
    const entries = this.entries[kind]
    const row = entries.get(id)
    if (row) {
      row.plays += listen.plays
      if (this.measured) row.seconds = (row.seconds ?? 0) + (listen.seconds ?? 0)
      if (!row.copy && listen.track) row.copy = { source: listen.source, track: listen.track }
      return
    }
    if (entries.size >= maxEntries) throw new Error('This listening period is too large to display.')
    entries.set(id, {
      id, title, subtitle, plays: listen.plays, seconds: this.measured ? listen.seconds ?? 0 : undefined,
      copy: listen.track ? { source: listen.source, track: listen.track } : undefined,
    })
  }

  snapshot(available: boolean, incomplete = false): StatsSnapshot {
    const collator = new Intl.Collator(this.locale, { numeric: true, sensitivity: 'base' })
    const rank = (kind: StatsKind, byTime = false) => [...this.entries[kind].values()]
      .filter(row => (byTime ? row.seconds ?? 0 : row.plays) > 0)
      .sort((a, b) => b[byTime ? 'seconds' : 'plays']! - a[byTime ? 'seconds' : 'plays']!
        || collator.compare(a.title, b.title) || a.id.localeCompare(b.id))
      .slice(0, 100)
    const buckets = new Map(this.buckets)
    if (this.period.range === 'allTime') {
      const year = new Date(Math.min(...buckets.keys()) * 1000)
      for (; unix(year) < this.interval[1]; year.setFullYear(year.getFullYear() + 1)) {
        const at = unix(year)
        if (!buckets.has(at)) buckets.set(at, 0)
      }
    }
    return {
      period: this.period, available, incomplete, plays: this.plays, seconds: this.measured ? this.seconds : undefined,
      songCount: this.entries.songs.size, artistCount: this.entries.artists.size,
      buckets: [...buckets].sort(([a], [b]) => a - b).map(([at, value]) => ({ at, value })),
      rankings: { artists: rank('artists'), songs: rank('songs'), albums: rank('albums') },
      byTime: this.measured ? { artists: rank('artists', true), songs: rank('songs', true), albums: rank('albums', true) } : undefined,
    }
  }
}
