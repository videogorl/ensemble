import type { PlaylistRow } from '../../lib/contract'
import { ListView } from './listView.svelte'
import type { Router } from './router.svelte'
import { paths } from './paths'

export const playlistGrouping = [
  { id: 'none', label: 'None' }, { id: 'type', label: 'Type' },
  { id: 'addedAt', label: 'Date Added' }, { id: 'modifiedAt', label: 'Date Modified' },
  { id: 'lastPlayedAt', label: 'Last Played' },
]

export function playlistList(router: Router) {
  return new ListView(router, [
    { id: 'title', label: 'Title' }, { id: 'trackCount', label: 'Track Count', descends: true },
    { id: 'durationSeconds', label: 'Duration', descends: true }, { id: 'addedAt', label: 'Date Added', descends: true },
    { id: 'modifiedAt', label: 'Date Modified', descends: true }, { id: 'lastPlayedAt', label: 'Last Played', descends: true },
  ] as const, paths.playlists)
}

const typeLabels = { shared: 'Shared Playlists', smart: 'Smart Playlists', plex: 'Your Playlists' }
const dateLabel = new Intl.DateTimeFormat(undefined, { month: 'long', year: 'numeric' })
interface PlaylistSection { id: string; title?: string; rows: PlaylistRow[] }

export function playlistSections(rows: PlaylistRow[], view: ReturnType<typeof playlistList>): PlaylistSection[] {
  const visible = view.matching(rows, row => [row.title])
  const sort = view.sort.id
  const direction = view.query.descending ? -1 : 1
  const ordered = [...visible].sort((a, b) => {
    if (sort === 'title') return direction * a.title.localeCompare(b.title, undefined, { numeric: true, sensitivity: 'base' })
    const left = a[sort]
    const right = b[sort]
    if (left === right) return a.title.localeCompare(b.title)
    if (left === undefined) return 1
    if (right === undefined) return -1
    return direction * (left - right)
  })
  const group = view.group
  if (group === 'type') return Object.entries(typeLabels).flatMap(([id, title]) => {
    const rows = ordered.filter(row => row.kind === id)
    return rows.length ? [{ id, title, rows }] : []
  })
  if (group !== 'addedAt' && group !== 'modifiedAt' && group !== 'lastPlayedAt') return [{ id: 'all', rows: ordered }]
  const now = new Date()
  const year = now.getFullYear()
  const month = now.getMonth()
  const day = now.getDate()
  const cutoffs = [
    { at: new Date(year, month, day).getTime(), title: 'Today' },
    { at: new Date(year, month, day - 7).getTime(), title: 'Past 7 Days' },
    { at: new Date(year, month, day - 30).getTime(), title: 'Past 30 Days' },
  ]
  const dates = Map.groupBy(ordered, row => {
    const date = new Date((row[group] ?? NaN) * 1000)
    if (!Number.isFinite(date.getTime())) return -Infinity
    return cutoffs.find(({ at }) => date.getTime() >= at)?.at
      ?? new Date(date.getFullYear(), date.getMonth(), 1).getTime()
  })
  return [...dates.entries()].sort(([a], [b]) => b - a).map(([date, rows]) => ({
    id: String(date),
    title: Number.isFinite(date) ? cutoffs.find(({ at }) => date === at)?.title ?? dateLabel.format(date) : 'No Date',
    rows,
  }))
}
