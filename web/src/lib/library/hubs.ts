import type { HomeItem, HomeShelf, SourceRow } from '../contract'
import { itemID, serverPath, validScope } from './plex'
import type { MediaContainer, PlexItem, PlexServer } from './plex'
import { sourceServerKey } from './source'

interface PlexHub {
  hubIdentifier?: string
  key?: string
  hubKey?: string
  title: string
  context?: string
  type?: string
  size?: number
  more?: boolean
  Metadata?: PlexItem[]
}

type Reference = {
  key: string
  kind: HomeItem['kind']
  section?: string
  added?: number
  played?: number
  plays?: number
}

export type Hub = { id: string; title: string; items: Reference[] }
export type SavedHubs = { key: string; shelves: Hub[] }

const limit = 12
const globalTitles = new Map([
  ['music.recent.added', 'Recently Added'],
  ['music.recent.played', 'Recently Played'],
  ['music.popular', 'Most Played'],
])

export async function loadHubs(server: Pick<PlexServer, 'container'>, section: string) {
  const response = await server.container('/hubs/sections/' + encodeURIComponent(section), {
    count: String(limit), includeLibrary: '1', includeExternalMedia: '1', excludeFields: 'summary',
  })
  return readHubs(response)
}

export function readHubs(response: MediaContainer & { Hub?: PlexHub[] }): Hub[] {
  const hubs = response.Hub ?? []
  const incomplete = () => new Error('Plex returned incomplete Home shelves.')
  if (!Array.isArray(hubs) || hubs.length !== response.size
    || (response.Hub === undefined && response.size === 0)
    || (response.totalSize !== undefined && response.totalSize !== hubs.length)
    || (response.offset !== undefined && response.offset !== 0)) throw incomplete()

  return hubs.flatMap(hub => {
    if (typeof hub?.title !== 'string') throw incomplete()
    const rows = hub.Metadata ?? []
    if (!Array.isArray(rows) || (hub.size !== undefined && hub.size !== rows.length)
      || (!rows.length && hub.size !== 0) || (hub.more && rows.length < limit)) throw incomplete()

    const identifier = hub.hubIdentifier ?? hub.key ?? hub.hubKey ?? hub.title
    if (typeof identifier !== 'string' || (hub.context !== undefined && typeof hub.context !== 'string')) throw incomplete()
    const normalized = identifier.replace(/\.\d+$/, '')
    const title = globalTitles.get(normalized)
    const id = title ? normalized : [normalized, hub.context?.trim(), hub.title.trim()].filter(Boolean).join('#')
    const items = rows.slice(0, limit).flatMap<Reference>(item => {
      if (!item || typeof item.title !== 'string' || !serverPath(item.key) || !itemID(item)) throw incomplete()
      const kind = (item.type ?? hub.type)?.toLowerCase()
      if (kind !== 'album' && kind !== 'track' && kind !== 'artist' && kind !== 'playlist') return []
      const section = String(item.librarySectionID ?? '')
      const finite = (value?: number) => Number.isFinite(value) ? value : undefined
      return [{ key: item.ratingKey!, kind, section: validScope(section) ? section : undefined,
        added: finite(item.addedAt), played: finite(item.lastViewedAt), plays: finite(item.viewCount) }]
    })
    return items.length ? [{ id, title: title ?? hub.title, items }] : []
  })
}

export function homeShelves(
  sources: Iterable<SourceRow>,
  saved: ReadonlyMap<string, Hub[]>,
  resolve: (kind: HomeItem['kind'], id: string) => HomeItem | undefined,
): HomeShelf[] {
  const enabled = new Map([...sources].filter(source => source.enabled).map(source => [source.key, source]))
  const groups = new Map<string, { title: string; kind: string; server?: string; hubs: number;
    entries: { item: HomeItem; ref: Reference; source: string; physical: string }[] }>()
  for (const source of enabled.values()) {
    const server = sourceServerKey(source.key)
    if (!server) continue
    for (const hub of saved.get(source.key) ?? []) {
      const global = globalTitles.has(hub.id)
      const id = global ? hub.id : `${server}|${hub.id}`
      const group = groups.get(id) ?? {
        title: hub.title, kind: hub.id, server: global ? undefined : source.server, hubs: 0, entries: [],
      }
      group.hubs++
      for (const ref of hub.items) {
        const owner = ref.section ? server + ':' + ref.section : source.key
        if (!enabled.has(owner)) continue
        const id = (ref.kind === 'playlist' ? server : owner) + '||' + ref.key
        const item = resolve(ref.kind, id)
        if (item) group.entries.push({ item, ref, source: owner,
          physical: JSON.stringify([ref.kind, ...owner.split(':').slice(2), ref.key]) })
      }
      groups.set(id, group)
    }
  }
  return [...groups].flatMap(([id, group]) => {
    if (globalTitles.has(group.kind) || group.hubs > 1) {
      group.entries.sort((a, b) => {
        const most = group.kind === 'music.popular'
        const date = most || group.kind === 'music.recent.played' ? 'played' : 'added'
        return (most ? (b.ref.plays ?? 0) - (a.ref.plays ?? 0) : 0)
          || (b.ref[date] ?? 0) - (a.ref[date] ?? 0)
          || (a.source + ':' + a.ref.key).localeCompare(b.source + ':' + b.ref.key, 'en')
      })
    }
    const seen = new Set<string>()
    const items = []
    for (const entry of group.entries) {
      const row = JSON.stringify([entry.item.kind, entry.item.row.id])
      if (seen.has(entry.physical) || seen.has(row)) continue
      seen.add(entry.physical)
      seen.add(row)
      items.push(entry.item)
      if (items.length === 40) break
    }
    return items.length ? [{ id, title: group.title, server: group.server, items }] : []
  })
}
