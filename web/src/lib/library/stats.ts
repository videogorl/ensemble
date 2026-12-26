import type {
  Cloud, Library, Listen, StatsEntry, StatsKind, StatsMetric, StatsMovement, StatsPeriod, StatsRange, StatsSnapshot,
} from '../contract'

export const statsRanges: Record<StatsRange, string> = {
  week: 'Week', month: 'Month', sixMonths: '6 Months', year: 'Year', allTime: 'All Time',
}

export type HiddenEntry = (kind: StatsKind, copy: StatsEntry['copy']) => boolean

export const statsKinds = ['artists', 'songs', 'albums'] as const

const unix = (date: Date) => date.getTime() / 1000
const current = () => new Date()
const maxEntries = 100_000
const comparisonMinimumDays = 7
const newMarkerMinimumEntries = 10
const newMarkerQuietDays = 3

async function withCutoff<Value>(cloud: Pick<Cloud, 'state' | 'listeningClearedAt'>,
  read: (cleared?: number) => Promise<Value>) {
  const scope = cloud.state.scope
  const cleared = await cloud.listeningClearedAt()
  const result = await read(cleared)
  if (scope !== cloud.state.scope) throw new Error('The iCloud account changed.')
  const latest = await cloud.listeningClearedAt()
  if (scope !== cloud.state.scope || cleared !== latest) throw new Error('Listening history changed. Try again.')
  return result
}

export function plexStatsWithCutoff(cloud: Pick<Cloud, 'state' | 'listeningClearedAt'>,
  library: Pick<Library, 'plexStats'>, periods: StatsPeriod[], source?: string) {
  return withCutoff(cloud, cleared => library.plexStats(periods, source, cleared))
}

export function plexInsightsWithCutoff(cloud: Pick<Cloud, 'state' | 'listeningClearedAt'>,
  library: Pick<Library, 'plexInsights'>, period: StatsPeriod, source?: string) {
  return withCutoff(cloud, cleared => library.plexInsights(period, source, cleared))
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

export function previousPeriod({ range, offset }: StatsPeriod): StatsPeriod | undefined {
  return range === 'allTime' ? undefined : { range, offset: offset - 1 }
}

export function startOfDay(at: number) {
  const date = new Date(at * 1000)
  return unix(new Date(date.getFullYear(), date.getMonth(), date.getDate()))
}

export function shiftDays(at: number, days: number) {
  const date = new Date(at * 1000)
  date.setDate(date.getDate() + days)
  return startOfDay(unix(date))
}

export const calendarDays = (from: number, to: number) => Math.round((startOfDay(to) - startOfDay(from)) / 86_400)

export function notableChange(value: number, previous: number, days: number) {
  if (days < comparisonMinimumDays || previous <= 0) return
  const change = (value - previous) / previous
  return Math.round(Math.abs(change) * 100) >= 10 ? change : undefined
}

export function firstWeekday(locale: string) {
  const info = new Intl.Locale(locale) as Intl.Locale & { getWeekInfo?(): { firstDay: number }; weekInfo?: { firstDay: number } }
  return ((info.getWeekInfo?.() ?? info.weekInfo)?.firstDay ?? 7) % 7
}

export function bucketFor(at: number, range: StatsRange, weekStart: number) {
  const date = new Date(at * 1000)
  const year = date.getFullYear()
  const month = date.getMonth()
  const day = date.getDate()
  if (range === 'allTime') return unix(new Date(year, 0, 1))
  if (range === 'year') return unix(new Date(year, month, 1))
  if (range === 'sixMonths') return unix(new Date(year, month, day - (date.getDay() - weekStart + 7) % 7))
  return unix(new Date(year, month, day))
}

export function nextBucket(at: number, range: StatsRange) {
  const date = new Date(at * 1000)
  if (range === 'allTime') date.setFullYear(date.getFullYear() + 1)
  else if (range === 'year') date.setMonth(date.getMonth() + 1)
  else date.setDate(date.getDate() + (range === 'sixMonths' ? 7 : 1))
  return unix(date)
}

const normalize = (value: string, locale: string) =>
  value.normalize('NFD').replace(/\p{M}/gu, '').toLocaleLowerCase(locale)

const words = (value: string) => value.split(/\s+/).filter(Boolean).join(' ')

function artistKey(name: string | undefined, locale: string) {
  const normalized = words(normalize(name ?? '', locale))
  return words(normalized.replace(/(?!\uFFFD)[\p{P}\p{S}]/gu, '')) || normalized
}

export function entryKeys(listen: Listen, locale: string) {
  const artist = artistKey(listen.artist, locale)
  const album = words(normalize(listen.album ?? '', locale))
  const song = words(normalize(listen.title ?? '', locale))
  return {
    artists: artist ? JSON.stringify([artist]) : undefined,
    albums: album ? JSON.stringify([album, artist]) : undefined,
    songs: song ? JSON.stringify([song, artist, album]) : undefined,
  }
}

export class StatsTotals {
  readonly interval: number[]
  readonly before?: StatsTotals
  private readonly entries: Record<StatsKind, Map<string, StatsEntry>> = {
    artists: new Map(), songs: new Map(), albums: new Map(),
  }
  private readonly buckets = new Map<number, number>()
  private readonly period: StatsPeriod
  private readonly measured: boolean
  private readonly locale: string
  private readonly weekStart: number
  private readonly now: Date
  private readonly isPartial: boolean
  private readonly stretchEnd: number = 0
  private stretch = 0
  private earliest = Infinity
  private plays = 0
  private seconds = 0

  constructor(period: StatsPeriod, measured: boolean, locale = 'en', now = current(), comparing = true) {
    this.period = period
    this.measured = measured
    this.locale = locale
    this.weekStart = firstWeekday(locale)
    this.now = now
    this.interval = statsInterval(period, now)
    const [start, end] = this.interval
    this.isPartial = unix(now) < end
    const previous = comparing ? previousPeriod(period) : undefined
    if (previous) {
      this.before = new StatsTotals(previous, measured, locale, now, false)
      const [from, until] = this.before.interval
      this.stretchEnd = Math.min(from + unix(now) - start, until)
    }
    const first = period.range === 'allTime' ? unix(new Date(now.getFullYear() - 4, 0, 1)) : start
    for (let at = first; at < end;) {
      const bucket = bucketFor(at, period.range, this.weekStart)
      this.buckets.set(bucket, 0)
      at = nextBucket(bucket, period.range)
    }
  }

  heard(at: number) { this.earliest = Math.min(this.earliest, at) }

  get reachesBack() {
    return !!this.before && this.earliest < shiftDays(this.before.interval[0], 1)
  }

  add(listen: Listen) {
    this.heard(listen.at)
    this.before?.add(listen)
    if (this.before && listen.at >= this.before.interval[0] && listen.at < this.stretchEnd) {
      this.stretch += this.weight(listen)
    }
    const [start, end] = this.interval
    if (listen.at < start || listen.at >= end) return
    this.plays += listen.plays
    this.seconds += listen.seconds ?? 0
    const bucket = bucketFor(listen.at, this.period.range, this.weekStart)
    this.buckets.set(bucket, (this.buckets.get(bucket) ?? 0) + this.weight(listen))
    const keys = entryKeys(listen, this.locale)
    const artist = listen.artist?.trim()
    if (keys.artists) this.addEntry('artists', keys.artists, artist!, undefined, listen)
    if (keys.albums) this.addEntry('albums', keys.albums, listen.album!.trim(), artist, listen)
    if (keys.songs) this.addEntry('songs', keys.songs, listen.title!.trim(), artist, listen)
  }

  private weight(listen: Listen) { return this.measured ? listen.seconds ?? 0 : listen.plays }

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

  ranked(kind: StatsKind, metric: StatsMetric, hidden?: HiddenEntry) {
    const collator = new Intl.Collator(this.locale, { numeric: true, sensitivity: 'base' })
    const [first, second] = metric === 'time' ? ['seconds', 'plays'] as const : ['plays', 'seconds'] as const
    return [...this.entries[kind].values()]
      .filter(row => (row[first] ?? 0) > 0 && !hidden?.(kind, row.copy))
      .sort((a, b) => b[first]! - a[first]! || (b[second] ?? 0) - (a[second] ?? 0)
        || collator.compare(a.title, b.title) || a.id.localeCompare(b.id))
  }

  private comparison() {
    if (!this.before || !this.reachesBack) return
    const [start, end] = this.interval
    const lastMoment = this.isPartial ? unix(this.now) : end - 1
    const previous = this.isPartial ? this.stretch : this.measured ? this.before.seconds : this.before.plays
    const change = notableChange(this.measured ? this.seconds : this.plays, previous, calendarDays(start, lastMoment) + 1)
    return change === undefined ? undefined : { change, isPartial: this.isPartial }
  }

  private movement(hidden?: HiddenEntry) {
    const before = this.before
    if (!before?.entries.songs.size) return
    const early = this.isPartial && calendarDays(this.interval[0], unix(this.now)) + 1 <= newMarkerQuietDays
    const metrics: StatsMetric[] = this.measured ? ['plays', 'time'] : ['plays']
    const movement: NonNullable<StatsSnapshot['movement']> = {}
    for (const kind of statsKinds) {
      const previous = metrics.map(metric => before.ranked(kind, metric, hidden))
      const heard = new Set(previous.flatMap(rows => rows.map(row => row.id)))
      for (const [index, metric] of metrics.entries()) {
        const ranks = new Map(previous[index].map((row, position) => [row.id, position + 1]))
        const marksNew = !early && ranks.size >= newMarkerMinimumEntries
        const marks: Record<string, StatsMovement> = movement[metric] ??= {}
        for (const [position, row] of this.ranked(kind, metric, hidden).slice(0, 100).entries()) {
          const rank = ranks.get(row.id)
          if (rank !== undefined && rank !== position + 1) marks[row.id] = rank
          else if (marksNew && !heard.has(row.id)) marks[row.id] = 'new'
        }
      }
    }
    return movement
  }

  snapshot(available: boolean, incomplete = false,
    { hidden, comparable = !incomplete }: { hidden?: HiddenEntry; comparable?: boolean } = {}): StatsSnapshot {
    const rank = (metric: StatsMetric) => ({
      artists: this.ranked('artists', metric, hidden).slice(0, 100),
      songs: this.ranked('songs', metric, hidden).slice(0, 100),
      albums: this.ranked('albums', metric, hidden).slice(0, 100),
    })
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
      rankings: rank('plays'),
      byTime: this.measured ? rank('time') : undefined,
      comparison: comparable ? this.comparison() : undefined,
      movement: comparable ? this.movement(hidden) : undefined,
    }
  }
}
