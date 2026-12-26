import type { MoodRow, SourceRow } from '../contract'
import { completePages, itemID, LibraryError, whole, type PlexServer } from './plex'
import { sourceServerKey } from './source'

interface MoodSource {
  source: string
  path: string
  server: PlexServer
}

interface MoodCopy extends MoodRow, MoodSource {
  key: string
}

export class Moods {
  private readonly known = new Map<string, { server: PlexServer; expires: number; result: Promise<MoodCopy[]> }>()

  async groups(sources: SourceRow[], servers: ReadonlyMap<string, PlexServer>, locale: string) {
    const available = sources.flatMap(({ key, enabled }) => {
      const server = enabled && servers.get(sourceServerKey(key)!)
      if (!server) return []
      const id = key.split(':')[3]
      return id ? [{ source: key, server, path: '/library/sections/' + encodeURIComponent(id) }] : []
    })
    const active = new Set(available.map(({ source }) => source))
    for (const source of this.known.keys()) {
      if (!active.has(source)) this.known.delete(source)
    }
    const results = await Promise.allSettled(available.map(source => this.list(source, locale)))
    if (results.length && results.every(result => result.status === 'rejected')) {
      throw new LibraryError('Couldn’t load moods from Plex.')
    }
    const groups = Map.groupBy(results.flatMap(result => result.status === 'fulfilled' ? result.value : []), mood => mood.id)
    return [...groups.values()].sort(([a], [b]) => a.name.localeCompare(b.name, locale))
  }

  private list(target: MoodSource, locale: string) {
    const { source, server, path } = target
    const known = this.known.get(source)
    if (known?.server === server && known.expires > Date.now()) return known.result
    const result = server.container(path + '/mood').then(page => whole(page).map(item => {
      if (typeof item?.key !== 'string' || !item.key || typeof item.title !== 'string' || !item.title.trim()) {
        throw new LibraryError('Plex returned an incomplete mood list.')
      }
      const name = item.title.trim()
      return { ...target, id: name.normalize('NFC').toLocaleLowerCase(locale), name, key: item.key }
    })).catch(error => {
      if (this.known.get(source)?.result === result) this.known.delete(source)
      throw error
    })
    this.known.set(source, { server, expires: Date.now() + 60_000, result })
    return result
  }
}

export async function moodTrackKeys({ path, server, key }: MoodCopy) {
  const tracks = await completePages(query => server.container(path + '/all', { ...query, type: '10', mood: key }), itemID)
  return tracks.flatMap(track => track.ratingKey ?? [])
}
