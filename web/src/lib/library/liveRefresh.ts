import { matchesSection, replaceSection, validMetadata } from './cache'
import type { Section } from './cache'
import type { ItemChange } from './live'
import { whole } from './plex'
import type { PlexItem, PlexServer } from './plex'

type Reader = Pick<PlexServer, 'container'>

const itemTypes = { artists: 'artist', albums: 'album', tracks: 'track' }

export async function updateLiveSection(reader: Reader, known: Section, sectionID: string,
  changes: ReadonlyMap<string, ItemChange> | null, commit: (section: Section) => Promise<void>) {
  const replace = () => replaceSection(reader, known, sectionID, commit, known.releaseFormats)
  if (!changes) return replace()
  const items = [...changes.values()]
  const ids = new Map(items.map(change => [change.id, change]))
  if (ids.size !== items.length || items.some(change => change.deleted)) return replace()
  const kinds = new Set([...ids.values()].map(change => change.kind))
  const knownCount = [...kinds].reduce((count, kind) => count
    + known[kind].filter(item => ids.get(item.ratingKey!)?.kind === kind).length, 0)
  if (knownCount !== ids.size) return replace()

  const updates = new Map<string, PlexItem>()
  const requested = [...ids.keys()]
  for (let start = 0; start < requested.length; start += 50) {
    const batch = new Set(requested.slice(start, start + 50))
    const page = await reader.container('/library/metadata/' + [...batch].join(','), {
      includeMedia: '1', includeElements: 'Media',
    })
    if (!matchesSection(page, sectionID)) throw new Error('Plex returned data for another library.')
    for (const item of whole(page)) {
      const id = item && validMetadata(item)
      if (!id || !batch.delete(id) || item.type !== itemTypes[ids.get(id)!.kind] || !matchesSection(item, sectionID)) {
        throw new Error('Plex returned incomplete item metadata.')
      }
      updates.set(id, item)
    }
    if (batch.size) throw new Error('Plex returned incomplete item metadata.')
  }
  const next = { ...known }
  for (const kind of kinds) {
    next[kind] = known[kind].map(item => {
      const id = item.ratingKey!
      return ids.get(id)?.kind === kind ? { ...item, ...updates.get(id) } : item
    })
  }
  await commit(next)
}
