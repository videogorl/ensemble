import type { StatsKind, StatsMovement, StatsPeriod, StatsRange, StatsSnapshot } from '../../lib/contract'
import { previousPeriod, statsInterval } from '../../lib/library/stats'

export const rankingTitles: Record<StatsKind, string> = {
  artists: 'Top Artists', songs: 'Top Songs', albums: 'Top Albums',
}

export const feedRanges: StatsRange[] = new Date().getMonth() === 11 ? ['year', 'week', 'month'] : ['week', 'month', 'year']

export const feedLabels = { week: 'This Week', month: 'This Month', year: 'This Year' }

export const currentTitles: Record<StatsRange, string> = {
  week: 'Today', month: 'This Month', sixMonths: 'Today', year: 'This Year', allTime: 'Today',
}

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

export function periodPhrase({ range, offset }: StatsPeriod) {
  const current = offset === 0
  switch (range) {
    case 'week': return current ? 'this week' : 'that week'
    case 'month': return current ? 'this month' : 'that month'
    case 'sixMonths': return current ? 'in the last 6 months' : 'in those 6 months'
    case 'year': return current ? 'this year' : 'that year'
    case 'allTime': return 'in all'
  }
}

function previousName({ range, offset }: StatsPeriod) {
  const current = offset === 0
  switch (range) {
    case 'week': return current ? 'last week' : 'the week before'
    case 'month': return current ? 'last month' : 'the month before'
    case 'sixMonths': return 'the 6 months before'
    case 'year': return current ? 'last year' : 'the year before'
    case 'allTime': return ''
  }
}

function comparisonWords(change: number) {
  const ratio = 1 + change
  if (ratio >= 2) {
    const times = Math.round(ratio)
    if (times > 10) return 'more than 10 times as much as'
    return times === 2 ? 'twice as much as' : `about ${times} times as much as`
  }
  if (ratio <= 0.5) return 'less than half as much as'
  return `${Math.round(Math.abs(change) * 100)}% ${change > 0 ? 'more' : 'less'} than`
}

export function comparisonText({ comparison, period }: StatsSnapshot) {
  if (!comparison) return
  const point = comparison.isPartial && period.range !== 'week'
    ? period.range === 'sixMonths' ? 'at this point in ' : 'at this point ' : ''
  const words = comparisonWords(comparison.change)
  return `${words[0].toUpperCase()}${words.slice(1)} ${point}${previousName(period)}`
}

export function movementText(movement: StatsMovement, rank: number, period: StatsPeriod) {
  if (movement === 'new') return `new ${periodPhrase(period)}`
  return movement > rank ? `up ${movement - rank} from ${movement}` : `down ${rank - movement} from ${movement}`
}

export const movementLabel = (period: StatsPeriod) => statsLabel(previousPeriod(period) ?? period)

export const number = (value: number) => new Intl.NumberFormat().format(value)
export const counted = (value: number, noun: string) => `${number(value)} ${noun}${value === 1 ? '' : 's'}`
export const minutes = (seconds: number) => counted(seconds > 0 ? Math.max(1, Math.round(seconds / 60)) : 0, 'minute')
export const percent = (fraction: number) => {
  const rounded = Math.round(fraction * 100)
  return rounded === 0 && fraction > 0 ? '<1%' : `${rounded}%`
}
