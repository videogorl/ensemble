import type {
  InsightCard, InsightKind, InsightPoint, InsightRow, InsightShare, Listen, StatsEntry, StatsInsights, StatsKind,
  StatsPeriod, StatsRange,
} from '../contract'
import {
  StatsTotals, bucketFor, calendarDays, entryKeys, nextBucket, notableChange, shiftDays, startOfDay,
} from './stats'

export const insightLabels: Record<InsightKind, string> = {
  listeningTime: 'Listening Time', listeningClock: 'Listening Clock', discovery: 'Discovery', devices: 'Devices',
  genres: 'Genres', decades: 'Decades', sources: 'Sources', onRepeat: 'On Repeat', topAlbum: 'Top Album',
  mostSkipped: 'Most Skipped', milestones: 'Milestones', playlists: 'Playlists & Stations',
}

export const insightKinds = Object.keys(insightLabels) as InsightKind[]

const patternKinds = new Set<InsightKind>([
  'listeningClock', 'discovery', 'devices', 'genres', 'decades', 'sources', 'topAlbum',
])
const patternMinimumSeconds = 30 * 60
const patternMinimumPlays = 5
const milestoneMinutes = [1_000, 5_000, 10_000, 25_000, 50_000, 100_000]
const unknownArtist = 'Unknown Artist'
const ownLibrary = 'Your library'

export interface InsightOptions {
  measured: boolean
  locale: string
  now?: Date
  hidden?: (copy: NonNullable<StatsEntry['copy']>) => boolean
  sourceName?: (key: string) => string | undefined
  playlist?: (id: string, source: string) => { id: string; title: string } | undefined
}

interface Tally {
  value: number
  plays: number
  artists: Map<string, number>
  members: Map<string, number>
}

type Unit = 'day' | 'week' | 'month' | 'year'

const barUnits: Record<StatsRange, Unit> = { week: 'day', month: 'day', sixMonths: 'week', year: 'month', allTime: 'year' }

function firstWeekday(locale: string) {
  const info = new Intl.Locale(locale) as Intl.Locale & { getWeekInfo?(): { firstDay: number }; weekInfo?: { firstDay: number } }
  return ((info.getWeekInfo?.() ?? info.weekInfo)?.firstDay ?? 7) % 7
}

function deviceKind(platform?: string, name = '') {
  if (!platform?.trim()) return name.trim() ? 'Other' : undefined
  switch (platform.trim().toLowerCase().replaceAll(' ', '')) {
    case 'ios': return /ipad/i.test(name) ? 'iPad' : 'iPhone'
    case 'ipados': return 'iPad'
    case 'macos': case 'macosx': case 'osx': return 'Mac'
    case 'tvos': return 'Apple TV'
    case 'watchos': return 'Apple Watch'
    case 'chrome': case 'safari': case 'firefox': case 'edge': case 'microsoftedge': case 'opera': case 'web': return 'Web'
    default: return platform.trim()
  }
}

const largest = <Value>(map: Map<Value, number>) => [...map].sort((a, b) => b[1] - a[1] || String(a[0]).localeCompare(String(b[0])))

const add = <Key>(map: Map<Key, number>, key: Key, value: number) => map.set(key, (map.get(key) ?? 0) + value)

function streaks(days: number[]) {
  let longest = 0, longestEnd = 0, run = 0, previous: number | undefined
  for (const day of days) {
    run = previous !== undefined && shiftDays(previous, 1) === day ? run + 1 : 1
    if (run > longest) { longest = run; longestEnd = day }
    previous = day
  }
  return { longest, longestEnd, last: run }
}

export function statsInsights(listens: Listen[], period: StatsPeriod, options: InsightOptions): StatsInsights {
  const { measured, locale, hidden, now = new Date() } = options
  const metric = measured ? 'time' : 'plays'
  const totals = new StatsTotals(period, measured, locale, now, false)
  let earliest = Infinity
  for (const listen of listens) {
    totals.add(listen)
    earliest = Math.min(earliest, listen.at)
  }
  const [from, end] = totals.interval
  const start = period.range === 'allTime' && Number.isFinite(earliest)
    ? new Date(new Date(earliest * 1000).getFullYear(), 0, 1).getTime() / 1000 : from
  const current = listens.filter(listen => listen.at >= start && listen.at < end)
  const weight = (listen: Listen) => measured ? listen.seconds ?? 0 : listen.plays
  const total = current.reduce((sum, listen) => sum + weight(listen), 0)
  if (total <= 0) return { cards: [] }

  const numbers = new Intl.NumberFormat(locale)
  const number = (value: number) => numbers.format(value)
  const counted = (value: number, noun: string) => `${number(value)} ${noun}${value === 1 ? '' : 's'}`
  const minuteCount = (seconds: number) => seconds > 0 ? Math.max(1, Math.round(seconds / 60)) : 0
  const amount = (value: number) => measured ? `${number(minuteCount(value))} min` : counted(value, 'play')
  const spelled = (value: number) => measured ? counted(minuteCount(value), 'minute') : counted(value, 'play')
  const noun = measured ? 'minute' as const : 'play' as const
  const units = `${noun}s`
  const shown = (value: number) => measured ? value / 60 : value
  const percent = (fraction: number) => {
    const rounded = Math.round(fraction * 100)
    return rounded === 0 && fraction > 0 ? '<1%' : `${rounded}%`
  }
  const yours = measured ? 'your listening time' : 'your plays'
  const whole = (known: number, qualifier: string) =>
    known < total * 0.995 ? `your ${measured ? 'listening' : 'plays'} ${qualifier}` : yours
  const format = (options: Intl.DateTimeFormatOptions) => new Intl.DateTimeFormat(locale, options)
  const date = (at: number) => new Date(at * 1000)
  const dayFormat = format({ month: 'short', day: 'numeric', year: 'numeric' })
  const dayName = (at: number) => dayFormat.format(date(at))
  const hourName = (hour: number) => format({ hour: 'numeric' }).format(new Date(2001, 0, 1, hour))
  const weekdayName = (day: number) => format({ weekday: 'long' }).format(new Date(2023, 0, 1 + day))
  const weekStart = firstWeekday(locale)
  const value = (entry: StatsEntry) => measured ? entry.seconds ?? 0 : entry.plays
  const visible = (entry: StatsEntry) => !entry.copy || !hidden?.(entry.copy)
  const artists = totals.ranked('artists', metric)
  const songs = totals.ranked('songs', 'plays')
  const artistByID = new Map(artists.map(entry => [entry.id, entry]))
  const songByID = new Map(songs.map(entry => [entry.id, entry]))
  const entryRow = (kind: StatsKind, entry: StatsEntry, detail: string, extra: Partial<InsightRow> = {}): InsightRow =>
    ({ title: entry.title, detail, kind, copy: entry.copy, ...extra })
  const entryRows = (kind: StatsKind, entries: StatsEntry[], section: string,
    detail: (entry: StatsEntry) => string, subtitle?: (entry: StatsEntry) => string | undefined) =>
    entries.map((entry, index) => entryRow(kind, entry, detail(entry),
      { subtitle: subtitle?.(entry), section: index === 0 ? section : undefined }))

  const days = new Map<number, number>()
  const clock = Array<number>(7 * 24).fill(0)
  for (const listen of current) {
    add(days, startOfDay(listen.at), weight(listen))
    const at = date(listen.at)
    clock[at.getDay() * 24 + at.getHours()] += weight(listen)
  }
  const listenedDays = [...days].filter(([, value]) => value > 0).sort(([a], [b]) => a - b)
  const today = startOfDay(now.getTime() / 1000)
  const streak = streaks(listenedDays.map(([day]) => day))
  const lastDay = listenedDays.at(-1)?.[0]
  const running = today >= start && today <= end && (lastDay === today || lastDay === shiftDays(today, -1)) ? streak.last : 0
  const [busiestDay, busiestValue] = largest(days)[0]
  const buckets = totals.snapshot(true).buckets
  const unit = barUnits[period.range]
  const cards: (InsightCard | undefined)[] = []

  function card(kind: InsightKind, parts: Omit<InsightCard, 'kind' | 'label' | 'rows'> & { rows?: InsightRow[] }): InsightCard {
    const label = kind === 'listeningTime' && !measured ? 'Plays' : insightLabels[kind]
    return { kind, label, rows: [], ...parts }
  }

  function listeningTime() {
    const drawn = buckets.filter(bucket => nextBucket(bucket.at, period.range) > start)
    const started = drawn.filter(bucket => bucket.at <= now.getTime() / 1000)
    if (!started.length) return
    const filling = start <= now.getTime() / 1000 && now.getTime() / 1000 < end ? started.at(-1) : undefined
    const complete = filling ? started.slice(0, -1) : started
    type Bars = typeof drawn
    const average = (bars: Bars) => bars.length ? bars.reduce((sum, bar) => sum + shown(bar.value), 0) / bars.length : 0
    const barsStart = (bars: Bars) => Math.max(bars[0].at, start)
    const barsEnd = (bars: Bars) => Math.min(nextBucket(bars.at(-1)!.at, period.range), end)
    const spanDays = (bars: Bars) => bars.length ? calendarDays(barsStart(bars), barsEnd(bars)) : 0
    const split = Math.floor(complete.length / 2)
    const earlier = complete.slice(0, split), recent = complete.slice(split)
    const earlierAverage = average(earlier), recentAverage = average(recent)
    const halfDays = Math.min(spanDays(earlier), spanDays(recent))
    const comparable = earlier.length > 0 && halfDays >= 7
    const change = comparable ? notableChange(recentAverage, earlierAverage, halfDays) : undefined
    const spanFormat = format(period.range === 'allTime' ? { year: 'numeric' }
      : period.range === 'year' ? { month: 'short' } : { month: 'short', day: 'numeric' })
    const spanName = (bars: Bars) => bars.length
      ? spanFormat.formatRange(date(barsStart(bars)), date(Math.max(barsStart(bars), barsEnd(bars) - 1))) : ''
    const headline = change !== undefined
      ? `On average, you listened ${change > 0 ? 'more' : 'less'} during ${spanName(recent)} than during ${spanName(earlier)}.`
      : measured ? `You ${filling ? 'have listened' : 'listened'} for ${spelled(total)}${filling ? ' so far' : ''}.`
        : `You ${filling ? 'have' : 'had'} ${spelled(total)}${filling ? ' so far' : ''}.`
    const facts = [running > 0
      ? `Current streak ${counted(running, 'day')} · longest ${counted(streak.longest, 'day')}`
      : `Longest streak ${counted(streak.longest, 'day')} · no current streak`]
    if (comparable) {
      for (const [bars, mean] of [[earlier, earlierAverage], [recent, recentAverage]] as const) {
        facts.push(`${spanName(bars)}: ${number(Math.round(mean))} ${measured ? 'min' : 'plays'} a ${unit} on average.`)
      }
    }
    if (filling && complete.length) {
      facts.push(`${unit === 'day' ? 'Today' : `This ${unit}`} is still going, so it is left out of the averages.`)
    }
    facts.push(`Busiest day: ${dayName(busiestDay)}, ${amount(busiestValue)}.`)
    const months = new Map<number, number>()
    for (const [day, value] of days) add(months, bucketFor(day, 'year'), value)
    if (months.size > 1) {
      const [month, value] = largest(months)[0]
      facts.push(`Busiest month: ${format({ month: 'long', year: 'numeric' }).format(date(month))}, ${amount(value)}.`)
    }
    const points = (comparable ? started : drawn)
      .map(bar => ({ at: bar.at, value: shown(bar.value), partial: bar === filling }))
    let spanStart = start
    let note: string | undefined
    const spanEnd = Math.max(Math.min(end, shiftDays(today, 1)), start)
    if (period.range === 'allTime') {
      const recentWeeks = shiftDays(today, -((date(today).getDay() - weekStart + 7) % 7) - 52 * 7)
      if (recentWeeks > spanStart && recentWeeks < spanEnd) {
        spanStart = recentWeeks
        note = 'Showing the last 53 weeks.'
      }
    }
    return card('listeningTime', {
      headline,
      number: complete.length ? number(Math.round(average(complete))) : number(measured ? minuteCount(total) : total),
      caption: complete.length ? `${units} a ${unit}, on average` : `${units} so far`,
      facts,
      chart: { type: 'bars', noun, unit, points, ...comparable ? { split, earlier: earlierAverage, recent: recentAverage } : {} },
      trend: change === undefined ? undefined : change > 0 ? 'up' : 'down',
      calendar: {
        start: spanStart, end: spanEnd, firstWeekday: weekStart, note, current: running, longest: streak.longest,
        days: listenedDays.map(([day, value]) => [day, shown(value)]),
      },
    })
  }

  function listeningClock() {
    const peak = clock.reduce((best, value, index) => value > clock[best] ? index : best, 0)
    if (!clock[peak]) return
    const recurs = (day: number) => listenedDays.filter(([at]) => date(at).getDay() === day).length >= 2
    const day = Math.floor(peak / 24), hour = peak % 24
    const byHour = Array.from({ length: 24 }, (_, hour) =>
      Array.from({ length: 7 }, (_, day) => clock[day * 24 + hour]).reduce((a, b) => a + b))
    const byDay = Array.from({ length: 7 }, (_, day) => clock.slice(day * 24, day * 24 + 24).reduce((a, b) => a + b))
    const busiest = byDay.indexOf(Math.max(...byDay))
    const top = clock.map((value, slot) => ({ value, slot })).filter(({ value }) => value > 0)
      .sort((a, b) => b.value - a.value || a.slot - b.slot).slice(0, 8)
    return card('listeningClock', {
      headline: recurs(day) ? `Your peak hour is ${hourName(hour)} on ${weekdayName(day)}s.`
        : `Your peak hour was ${hourName(hour)} on ${weekdayName(day)}.`,
      number: hourName(hour),
      caption: `peak hour, ${weekdayName(day)}${recurs(day) ? 's' : ''}`,
      facts: [
        recurs(busiest) ? `Your busiest day of the week is ${weekdayName(busiest)}.` : `Your busiest day was ${weekdayName(busiest)}.`,
        `Across all days, you listen most around ${hourName(byHour.indexOf(Math.max(...byHour)))}.`,
      ],
      chart: { type: 'clock', noun, values: clock.map(shown), firstWeekday: weekStart },
      rows: [
        ...top.map(({ value, slot }, index) => ({
          title: `${hourName(slot % 24)}, ${weekdayName(Math.floor(slot / 24))}s`, detail: amount(value),
          section: index === 0 ? 'Top Hours' : undefined,
        })),
        ...Array.from({ length: 7 }, (_, position) => {
          const day = (weekStart + position) % 7
          return { title: weekdayName(day), detail: amount(byDay[day]), section: position === 0 ? 'By Weekday' : undefined }
        }),
      ],
    })
  }

  function discovery() {
    if (!(earliest < start)) return
    const first = new Map<string, number>()
    for (const listen of listens) {
      const key = entryKeys(listen, locale).artists
      if (key && listen.at < end) first.set(key, Math.min(first.get(key) ?? Infinity, listen.at))
    }
    const fresh = artists.filter(entry => first.get(entry.id)! >= start)
    if (!fresh.length) return
    const freshValue = fresh.reduce((sum, entry) => sum + value(entry), 0)
    const fraction = Math.min(freshValue / total, 1)
    const since = format({ month: 'short', year: 'numeric' })
    return card('discovery', {
      headline: `You discovered ${counted(fresh.length, 'new artist')}, ${percent(fraction)} of ${yours}.`,
      number: number(fresh.length),
      caption: `artist${fresh.length === 1 ? '' : 's'} first heard in this period`,
      facts: [
        `New artists took ${amount(freshValue)} of ${amount(total)}.`,
        'A new artist is one you had not played before this period began.',
      ],
      chart: { type: 'shares', shares: [
        { label: 'New artists', fraction }, { label: 'Familiar artists', fraction: 1 - fraction },
      ] },
      rows: [
        ...entryRows('artists', fresh.filter(visible).slice(0, 100), 'New Artists',
          entry => amount(value(entry)), entry => `First heard ${dayName(first.get(entry.id)!)}`),
        ...entryRows('artists', artists.filter(entry => first.get(entry.id)! < start && visible(entry)).slice(0, 20),
          'Familiar Artists', entry => amount(value(entry)), entry => `Since ${since.format(date(first.get(entry.id)!))}`),
      ],
    })
  }

  function tallies(groupsFor: (listen: Listen) => { group: string; scale?: number; member?: string }[]) {
    const groups = new Map<string, Tally>()
    for (const listen of current) {
      for (const { group, scale = 1, member } of groupsFor(listen)) {
        const tally = groups.get(group) ?? { value: 0, plays: 0, artists: new Map(), members: new Map() }
        groups.set(group, tally)
        tally.value += weight(listen) * scale
        tally.plays += listen.plays
        const key = entryKeys(listen, locale).artists
        if (key) add(tally.artists, key, weight(listen) * scale)
        if (member) add(tally.members, member, weight(listen) * scale)
      }
    }
    return groups
  }

  function sections(groups: [string, Tally][], showsPlays: boolean, groupName: (title: string) => string = title => title) {
    const sum = groups.reduce((sum, [, tally]) => sum + tally.value, 0)
    return groups.flatMap(([title, tally]): InsightRow[] => {
      const group = groupName(title)
      const measures = [amount(tally.value), showsPlays && measured ? counted(tally.plays, 'play') : '',
        percent(tally.value / Math.max(sum, 1))].filter(Boolean).join(' · ')
      const top = largest(tally.artists).slice(0, 8)
        .flatMap(([id, value]) => {
          const entry = artistByID.get(id)
          return entry && visible(entry) ? [{ entry, value }] : []
        }).slice(0, 5)
      const members = largest(tally.members)
      const listsMembers = members.length > 1 || (members.length === 1 && members[0][0] !== title)
      if (!top.length && !listsMembers) return [{ title, detail: measures, group }]
      const header = `${title} · ${measures}`
      return [
        ...listsMembers ? members.map(([member, value], index) =>
          ({ title: member, detail: amount(value), section: index === 0 ? header : undefined, group })) : [],
        ...top.map(({ entry, value }, index) => entryRow('artists', entry, amount(value),
          { section: index === 0 && !listsMembers ? header : undefined, group })),
      ]
    })
  }

  const ranked = (groups: Map<string, Tally>) => [...groups]
    .sort((a, b) => b[1].value - a[1].value || a[0].localeCompare(b[0]))

  function shareCard(kind: InsightKind, groups: [string, Tally][], noun: string, qualifier: string,
    sentence: (top: string, percent: string, whole: string) => string, maxRows = 6, chronological = false) {
    const sum = groups.reduce((sum, [, tally]) => sum + tally.value, 0)
    if (sum <= 0 || groups.length < 2) return
    const [top, tally] = groups[0]
    const listed = groups.slice(0, maxRows)
    if (chronological) listed.sort(([a], [b]) => a.localeCompare(b))
    const known = qualifier && sum < total * 0.995 ? ` ${qualifier}` : ''
    return card(kind, {
      headline: sentence(top, percent(tally.value / sum), qualifier ? whole(sum, qualifier) : yours),
      number: number(groups.length),
      caption: `${noun}${groups.length === 1 ? '' : 's'}`,
      facts: [`${top} led with ${amount(tally.value)} of ${amount(sum)}${known}.`],
      chart: { type: 'shares', shares: listed.map(([label, tally]) => ({ label, fraction: tally.value / sum })) },
    })
  }

  function devices() {
    const groups = tallies(listen => {
      const kind = deviceKind(listen.platform, listen.device)
      return kind ? [{ group: kind, member: listen.device || undefined }] : []
    })
    const list = ranked(groups)
    const known = list.reduce((sum, [, tally]) => sum + tally.value, 0)
    if (known <= 0 || list.length < 2) return
    const [top, tally] = list[0]
    const where = top === 'Web' ? 'the web' : top === 'Other' ? 'other devices' : top
    return card('devices', {
      headline: `${percent(tally.value / known)} of ${whole(known, 'with a known device')} was on ${where}.`,
      number: number(list.length),
      caption: `kind${list.length === 1 ? '' : 's'} of device`,
      facts: known / total < 0.995 ? [`Device information covers ${percent(known / total)} of ${yours}.`] : [],
      chart: { type: 'shares', shares: list.slice(0, 6).map(([label, tally]) => ({ label, fraction: tally.value / known })) },
      rows: sections(list.slice(0, 8), true),
    })
  }

  function genres() {
    const list = ranked(tallies(listen =>
      (listen.genres ?? []).filter(Boolean).map((group, _, all) => ({ group, scale: 1 / all.length }))))
    const result = shareCard('genres', list, 'genre', 'with a known genre',
      (top, share, whole) => `${top} made up ${share} of ${whole}.`)
    return result && { ...result, rows: sections(list.slice(0, 8), false) }
  }

  function decades() {
    const list = ranked(tallies(listen =>
      listen.year && listen.year > 0 ? [{ group: `${Math.floor(listen.year / 10) * 10}s` }] : []))
    const result = shareCard('decades', list, 'decade', 'with a known year',
      (top, share, whole) => `Music from the ${top} made up ${share} of ${whole}.`, 12, true)
    return result && { ...result, rows: sections(list, false) }
  }

  function sources() {
    const keys = new Set(current.filter(listen => weight(listen) > 0).map(listen => listen.source))
    const isApple = (key: string) => key.startsWith('appleMusic:')
    const name = (key: string) => isApple(key) ? 'Apple Music' : options.sourceName?.(key) ?? 'Another library'
    const rollsUp = [...keys].some(isApple) && [...keys].some(key => !isApple(key))
    const shareName = (key: string) => rollsUp && !isApple(key) ? ownLibrary : name(key)
    const list = ranked(tallies(listen => keys.has(listen.source) ? [{ group: shareName(listen.source) }] : []))
    const result = shareCard('sources', list, 'source', '', (top, share, whole) => `${top} accounted for ${share} of ${whole}.`)
    if (!result) return
    const sum = list.reduce((sum, [, tally]) => sum + tally.value, 0)
    const byName = ranked(tallies(listen => keys.has(listen.source) ? [{ group: name(listen.source) }] : []))
    const shareNames = new Map([...keys].map(key => [name(key), shareName(key)]))
    return {
      ...result,
      number: percent(list[0][1].value / sum),
      caption: `from ${list[0][0] === ownLibrary ? 'your library' : list[0][0]}`,
      rows: sections(byName.slice(0, 8), true, title => shareNames.get(title) ?? title),
    }
  }

  function onRepeat() {
    const counts = new Map<string, number>()
    for (const listen of current) {
      const key = entryKeys(listen, locale).songs
      if (key && listen.plays) add(counts, JSON.stringify([startOfDay(listen.at), key]), listen.plays)
    }
    const pairs = [...counts].flatMap(([pair, plays]) => {
      const [day, key] = JSON.parse(pair) as [number, string]
      const song = songByID.get(key)
      return plays >= 2 && song ? [{ day, plays, song }] : []
    }).sort((a, b) => b.plays - a.plays || a.day - b.day)
    const repeats = pairs.slice(0, 100).filter(({ song }) => visible(song))
    const winner = repeats[0]
    if (!winner) return
    const perBucket = new Map<number, number>()
    for (const listen of current) {
      if (entryKeys(listen, locale).songs === winner.song.id) add(perBucket, bucketFor(listen.at, period.range), listen.plays)
    }
    return card('onRepeat', {
      headline: `You played ${winner.song.title} ${counted(winner.plays, 'time')} on ${dayName(winner.day)}.`,
      number: number(winner.plays),
      caption: 'plays in one day',
      facts: [
        `${winner.song.title} by ${winner.song.subtitle ?? unknownArtist}.`,
        `${winner.song.title} had ${counted(winner.song.plays, 'play')} in all this period.`,
      ],
      chart: { type: 'bars', noun: 'play', unit, points: buckets.map(({ at }) => ({ at, value: perBucket.get(at) ?? 0 })) },
      rows: repeats.slice(0, 20).map(({ song, plays, day }, index) => entryRow('songs', song, counted(plays, 'play'), {
        subtitle: `${song.subtitle ?? unknownArtist} · ${dayName(day)}`,
        section: index === 0 ? 'Biggest Repeat Days' : undefined,
      })),
    })
  }

  const songDetail = (entry: StatsEntry) => measured
    ? `${counted(entry.plays, 'play')} · ${amount(entry.seconds ?? 0)}` : counted(entry.plays, 'play')

  function topAlbum() {
    const albums = totals.ranked('albums', metric).slice(0, 20).filter(visible)
    if (albums.length < 2) return
    const top = albums[0]
    const onAlbum = new StatsTotals(period, measured, locale, now, false)
    for (const listen of current) if (entryKeys(listen, locale).albums === top.id) onAlbum.add(listen)
    return card('topAlbum', {
      headline: `${top.title} by ${top.subtitle ?? unknownArtist} was your top album.`,
      number: number(measured ? Math.round(value(top) / 60) : value(top)),
      caption: units,
      facts: [`${percent(value(top) / total)} of ${yours}.`, `${counted(top.plays, 'completed play')} across its songs.`],
      chart: { type: 'shares', shares: albums.slice(0, 5).map(entry => ({ label: entry.title, fraction: value(entry) / total })) },
      rows: entryRows('songs', onAlbum.ranked('songs', metric).slice(0, 50).filter(visible), `Songs on ${top.title}`, songDetail),
    })
  }

  function mostSkipped() {
    const skipped = new Map<string, { entry: StatsEntry; skips: number }>()
    for (const listen of current) {
      const key = listen.skipped ? entryKeys(listen, locale).songs : undefined
      if (!key) continue
      const found = skipped.get(key) ?? { skips: 0, entry: {
        id: key, title: listen.title!.trim(), subtitle: listen.artist?.trim(), plays: songByID.get(key)?.plays ?? 0,
        copy: listen.track ? { source: listen.source, track: listen.track } : undefined,
      } }
      found.skips++
      skipped.set(key, found)
    }
    const list = [...skipped.values()]
      .sort((a, b) => b.skips - a.skips || a.entry.title.localeCompare(b.entry.title, locale))
      .slice(0, 40).filter(({ entry }) => visible(entry))
    if (!list.length) return
    const [top] = list
    const five = list.slice(0, 5)
    const sum = five.reduce((sum, { skips }) => sum + skips, 0)
    return card('mostSkipped', {
      headline: `${top.entry.title} is the song you skipped most, ${counted(top.skips, 'time')}.`,
      number: number(top.skips),
      caption: top.skips === 1 ? 'skip' : 'skips',
      facts: [
        `By ${top.entry.subtitle ?? unknownArtist}.`,
        'A skip is moving on after at least two seconds but before 90% of the song.',
      ],
      chart: { type: 'shares', shares: five.map(({ entry, skips }) => ({ label: entry.title, fraction: skips / sum })) },
      rows: list.map(({ entry, skips }, index) => entryRow('songs', entry,
        [counted(skips, 'skip'), entry.plays ? counted(entry.plays, 'play') : ''].filter(Boolean).join(' · '),
        { subtitle: entry.subtitle, section: index === 0 ? 'Most Skipped' : undefined })),
    })
  }

  function milestones() {
    if (!measured || !listenedDays.length) return
    const before = listens.reduce((sum, listen) => listen.at < start ? sum + (listen.seconds ?? 0) : sum, 0)
    let running = before
    const points: InsightPoint[] = []
    const crossed: { minutes: number; day: number }[] = []
    const thresholds = milestoneMinutes.filter(minutes => minutes * 60 > before)
    for (const [day, seconds] of listenedDays) {
      running += seconds
      points.push({ at: day, value: running / 60 })
      while (thresholds.length && thresholds[0] * 60 <= running) crossed.push({ minutes: thresholds.shift()!, day })
    }
    const busiest = `${dayName(busiestDay)}, ${amount(busiestValue)}`
    const latest = crossed.at(-1)
    return card('milestones', {
      headline: latest ? `You passed ${number(latest.minutes)} minutes of listening on ${dayName(latest.day)}.`
        : `Your biggest listening day was ${dayName(busiestDay)}, ${spelled(busiestValue)}.`,
      number: number(latest ? latest.minutes : Math.round(busiestValue / 60)),
      caption: latest ? 'minutes passed' : 'minutes on your biggest day',
      facts: [
        ...crossed.length ? ['A milestone counts all your listening, not only this period.'] : [],
        `Total so far: ${amount(running)}.`,
      ],
      chart: { type: 'cumulative', points, marks: crossed.map(({ day }) => day) },
      rows: [
        ...[...crossed].reverse().map(({ minutes, day }) =>
          ({ title: `${number(minutes)} minutes`, detail: `Passed ${dayName(day)}` })),
        { title: 'Biggest listening day', detail: busiest },
        { title: 'Longest streak', detail: `${counted(streak.longest, 'day')}, ending ${dayName(streak.longestEnd)}` },
        { title: 'Variety', detail: `${counted(artists.length, 'artist')} and ${counted(totals.ranked('songs', metric).length, 'song')}` },
        ...period.range === 'allTime' ? [{ title: 'Your first listen', detail: dayName(earliest) }] : [],
      ],
      compactRows: 3,
    })
  }

  function playlists() {
    if (!measured) return
    const rows = new Map<string, { title: string; value: number; plays: number; id?: string; station?: boolean }>()
    let known = 0
    for (const listen of current) {
      const { kind, id } = listen.context ?? {}
      if (!kind) continue
      known += weight(listen)
      if (kind !== 'station' && (kind !== 'playlist' || !id)) continue
      const found = kind === 'playlist' ? options.playlist?.(id!, listen.source) : undefined
      const title = kind === 'station' ? 'Stations' : found?.title ?? 'Playlists not in this library'
      const key = JSON.stringify([kind, title])
      const row = rows.get(key) ?? { title, value: 0, plays: 0, id: found?.id, station: kind === 'station' }
      row.value += weight(listen)
      row.plays += listen.plays
      rows.set(key, row)
    }
    const list = [...rows.values()].sort((a, b) => b.value - a.value || a.title.localeCompare(b.title, locale))
    const top = list[0]
    if (!top) return
    const listed = Math.max(list.reduce((sum, row) => sum + row.value, 0), 1)
    const stations = list.find(row => row.station)
    const inPlaylists = list.filter(row => !row.station)
    const facts: string[] = []
    if (inPlaylists.length) {
      facts.push(`Playlists: ${amount(inPlaylists.reduce((sum, row) => sum + row.value, 0))} over ${counted(inPlaylists.reduce((sum, row) => sum + row.plays, 0), 'play')}.`)
    }
    if (stations) {
      facts.push(`Stations: ${amount(stations.value)} · ${counted(stations.plays, 'play')}. They are totalled together because the app does not record which station a play came from.`)
    }
    if (known / total < 0.995) {
      facts.push(`Where a song was played from is recorded for ${percent(known / total)} of ${yours}. Only plays made in Ensemble record it.`)
    }
    return card('playlists', {
      headline: top.station ? `You spent ${spelled(top.value)} listening to stations.` : `You spent ${spelled(top.value)} in ${top.title}.`,
      number: number(Math.round(listed / 60)),
      caption: 'minutes in playlists and stations',
      facts,
      chart: { type: 'shares', shares: list.slice(0, 5).map((row): InsightShare => ({ label: row.title, fraction: row.value / listed })) },
      rows: list.map(row => ({
        title: row.title, detail: `${amount(row.value)} · ${counted(row.plays, 'play')}`, playlistID: row.id,
      })),
    })
  }

  cards.push(listeningTime(), listeningClock(), discovery(), devices(), genres(), decades(), sources(), onRepeat(),
    topAlbum(), mostSkipped(), milestones(), playlists())
  const plays = current.reduce((sum, listen) => sum + listen.plays, 0)
  const thin = plays < patternMinimumPlays || (measured && total < patternMinimumSeconds)
  return {
    cards: cards.filter((card): card is InsightCard => !!card && !(thin && patternKinds.has(card.kind))),
    thin: thin ? `More cards appear once a period has ${measured ? `${patternMinimumSeconds / 60} minutes and ` : ''}${patternMinimumPlays} plays.` : undefined,
  }
}
