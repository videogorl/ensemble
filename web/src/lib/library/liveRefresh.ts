import { loadPlaylistEntries, loadPlaylistHeaders, replaceSection, sameCatalogData, validMetadata } from './cache'
import type { PlaylistData, Section } from './cache'
import type { ItemChange } from './live'
import { whole } from './plex'
import type { PlexServer } from './plex'

type Reader = Pick<PlexServer, 'container'>

const itemTypes = { artists: 'artist', albums: 'album', tracks: 'track' }

export async function updateLiveSection(reader: Reader, known: Section, sectionID: string,
  changes: ReadonlyMap<string, ItemChange> | null, commit: (section: Section) => Promise<void>) {
  if (!changes || [...changes.values()].some(change => change.deleted
    || !known[change.kind].some(item => item.ratingKey === change.id))) {
    return replaceSection(reader, known, sectionID, commit, known.releaseFormats)
  }
  const next = { ...known }
  for (const { id, kind } of changes.values()) {
    const items = whole(await reader.container('/library/metadata/' + id, { includeMedia: '1', includeElements: 'Media' }))
    const item = items[0]
    if (items.length !== 1 || !item || validMetadata(item) !== id || item.type !== itemTypes[kind]
      || (item.librarySectionID != null && String(item.librarySectionID) !== sectionID)) {
      throw new Error('Plex returned incomplete item metadata.')
    }
    next[kind] = next[kind].map(old => old.ratingKey === id ? { ...old, ...item } : old)
  }
  await commit(next)
}

export async function updateLivePlaylists(reader: Reader, known: PlaylistData, touched: ReadonlySet<string>) {
  let complete = false
  const headers = await loadPlaylistHeaders({
    container: async (path, query) => {
      const page = await reader.container(path, query)
      complete = page.totalSize === page.size && (page.size === 0 || Array.isArray(page.Metadata))
      return page
    },
  })
  const prior = new Map(known.lists.map(list => [list.item.ratingKey, list]))
  const lists: PlaylistData['lists'] = []
  for (const item of headers) {
    const before = prior.get(item.ratingKey)
    prior.delete(item.ratingKey)
    if (before && !touched.has('*') && !touched.has(item.ratingKey!) && sameCatalogData(before.item, item)) lists.push(before)
    else lists.push({ item, entries: await loadPlaylistEntries(reader, item) })
  }
  if (!complete) lists.push(...prior.values())
  return { ...known, lists }
}
