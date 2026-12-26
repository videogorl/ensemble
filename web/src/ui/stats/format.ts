import type { StatsKind, StatsPeriod, StatsRange } from '../../lib/contract'
import { statsInterval } from '../../lib/library/stats'

export const rankingTitles: Record<StatsKind, string> = {
  artists: 'Top Artists', songs: 'Top Songs', albums: 'Top Albums',
}

export const feedRanges: StatsRange[] = new Date().getMonth() === 11 ? ['year', 'week', 'month'] : ['week', 'month', 'year']

export const feedLabels = { week: 'This Week', month: 'This Month', year: 'This Year' }

export function statsLabel(period: StatsPeriod) {
  if (period.range === 'allTime') return 'All Time'
  const [start, end] = statsInterval(period)
  const from = new Date(start * 1000)
  const until = new Date(end * 1000 - 1)
  if (period.range === 'year') return String(from.getFullYear())
  return new Intl.DateTimeFormat(undefined, {
    month: 'short', day: period.range === 'week' ? 'numeric' : undefined, year: 'numeric',
  }).formatRange(from, until)
}

export const number = (value: number) => new Intl.NumberFormat().format(value)
export const counted = (value: number, noun: string) => `${number(value)} ${noun}${value === 1 ? '' : 's'}`
export const minutes = (seconds: number) => seconds > 0 && seconds < 60 ? '<1 minute' : counted(Math.floor(seconds / 60), 'minute')
