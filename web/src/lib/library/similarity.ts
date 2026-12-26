import type { Catalog, Media } from './catalog'
import type { PlexServer } from './plex'

export async function nearestTracks(
  ids: string[],
  catalog: Catalog,
  serverFor: (media: Media) => Promise<PlexServer>,
  current: () => boolean,
) {
  const copies = new Map<string, Map<string, Set<string>>>()
  const seeds = new Map<string, Media>()
  for (const id of ids) {
    const available = catalog.copies(id, 'play')
    const seed = catalog.ratingCopy(id)?.media ?? available[0]
    if (seed) seeds.set(id, seed)
    for (const media of available) {
      const tracks = copies.get(media.serverKey) ?? new Map<string, Set<string>>()
      copies.set(media.serverKey, tracks)
      const key = media.item.ratingKey!
      const matches = tracks.get(key) ?? new Set<string>()
      tracks.set(key, matches)
      matches.add(id)
    }
  }

  const work = seeds.entries()
  const rows = new Map<string, Record<string, number>>()
  async function read() {
    for (const [id, media] of work) {
      if (!current()) return
      try {
        const server = await serverFor(media)
        if (!current()) return
        const page = await server.container('/library/metadata/' + encodeURIComponent(media.item.ratingKey!) + '/nearest', {
          limit: '50', maxDistance: '1.0', excludeElements: 'Media,Image,Guid', excludeFields: 'summary',
        })
        const entries = new Map<string, number>()
        for (const item of page.Metadata?.slice(0, 50) ?? []) {
          if (!item.ratingKey || typeof item.distance !== 'number' || !Number.isFinite(item.distance)) continue
          for (const match of copies.get(media.serverKey)?.get(item.ratingKey) ?? []) {
            if (match !== id) entries.set(match, Math.min(item.distance, entries.get(match) ?? Infinity))
          }
        }
        if (entries.size) rows.set(id, Object.fromEntries(entries))
      } catch {}
    }
  }
  await Promise.all(Array.from({ length: Math.min(4, seeds.size) }, read))
  return current() ? Object.fromEntries(rows) : {}
}
