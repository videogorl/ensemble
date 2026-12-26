import type { AlbumDetails, AlbumRow, ArtistDetails } from '../contract'
import type { Catalog, Media } from './catalog'
import { itemID, serverPath, validScope, whole } from './plex'
import type { PlexItem, PlexServer } from './plex'

export const metadataPath = (id: string) => '/library/metadata/' + encodeURIComponent(id)

export async function metadata(server: Pick<PlexServer, 'container'>, id: string, query?: Record<string, string>) {
  const [item, extra] = whole(await server.container(metadataPath(id), query))
  if (!extra && item?.ratingKey === id && serverPath(item.key)) return item
}

type ServerFor = (media: Media) => Promise<PlexServer>
type Related = { key: string; section?: number }

const text = (value?: string) => typeof value === 'string' ? value.trim() || undefined : undefined
const names = (value?: { tag: string }[]) => Array.isArray(value) ? value.flatMap(item => text(item?.tag) ?? []) : []
const distinct = (values: string[]) => [...new Map(values.map(value => [value.toLowerCase(), value])).values()]

class DetailCache {
  private readonly servers = new WeakMap<PlexServer, Map<string, Promise<unknown>>>()

  read<T>(server: PlexServer, path: string, load: () => Promise<T>): Promise<T> {
    const entries = this.servers.get(server) ?? new Map<string, Promise<unknown>>()
    this.servers.set(server, entries)
    const current = entries.get(path) as Promise<T> | undefined
    const next = current ?? load().catch(error => {
      if (entries.get(path) === next) entries.delete(path)
      throw error
    })
    entries.delete(path)
    entries.set(path, next)
    if (entries.size > 48) entries.delete(entries.keys().next().value!)
    return next
  }
}

export class Details {
  private readonly cache = new DetailCache()

  private async fields(media: Media, serverFor: ServerFor) {
    const id = media.item.ratingKey!
    try {
      const server = await serverFor(media)
      return await this.cache.read(server, metadataPath(id), () => metadata(server, id)) ?? media.item
    } catch { return media.item }
  }

  async album(catalog: Catalog, id: string, serverFor: ServerFor): Promise<AlbumDetails | undefined> {
    const page = catalog.album(id)
    if (!page) return
    const copies = catalog.copies(id, 'album')
    const moreBy = catalog.artist(page.album.artistID ?? '')?.albums.filter(row => row.id !== id) ?? []
    const [fields, related] = await Promise.all([
      Promise.all(copies.map(copy => this.fields(copy, serverFor))),
      this.relatedAlbums(copies, id, catalog, serverFor),
    ])
    return {
      summary: fields.map(item => text(item.summary)).find(Boolean),
      label: fields.map(item => text(item.studio)).find(Boolean),
      released: fields.map(item => text(item.originallyAvailableAt)).find(Boolean),
      genres: distinct(fields.flatMap(item => names(item.Genre))),
      styles: distinct(fields.flatMap(item => names(item.Style))),
      moreBy, related,
    }
  }

  private async relatedAlbums(copies: Media[], id: string, catalog: Catalog, serverFor: ServerFor) {
    for (const copy of copies) {
      try {
        const server = await serverFor(copy)
        const path = metadataPath(copy.item.ratingKey!) + '/related'
        const references = await this.cache.read(server, path, async () => {
          const response: { Hub?: { type?: string; Metadata?: PlexItem[] }[] } = await server.container(path) as
            Awaited<ReturnType<PlexServer['container']>> & { Hub?: { type?: string; Metadata?: PlexItem[] }[] }
          const entries = response.Hub?.find(hub => hub?.type === 'album')?.Metadata
          return (Array.isArray(entries) ? entries.slice(0, 40) : []).flatMap<Related>(item => {
            const key = item && itemID(item)
            return key ? [{ key, section: item.librarySectionID }] : []
          })
        })
        const albums = new Map<string, AlbumRow>()
        for (const ref of references) {
          const section = String(ref.section ?? '')
          const source = validScope(section) ? copy.serverKey + ':' + section : copy.source
          const row = catalog.homeItem('album', source + '||' + ref.key)
          if (row?.kind === 'album' && row.row.id !== id) albums.set(row.row.id, row.row)
        }
        if (albums.size) return [...albums.values()]
      } catch {}
    }
    return []
  }

  async artist(catalog: Catalog, id: string, serverFor: ServerFor): Promise<ArtistDetails | undefined> {
    const page = catalog.artist(id)
    if (!page) return
    const fields = await Promise.all(catalog.copies(id, 'artist').map(copy => this.fields(copy, serverFor)))
    const similar = new Set(distinct(fields.flatMap(item => names(item.Similar))).map(name => name.toLowerCase()))
    return {
      biography: fields.map(item => text(item.summary)).find(Boolean),
      country: fields.flatMap(item => names(item.Country))[0],
      genres: distinct(fields.flatMap(item => names(item.Genre))),
      styles: distinct(fields.flatMap(item => names(item.Style))),
      related: similar.size ? catalog.artistRows.filter(row => row.id !== id && similar.has(row.name.toLowerCase())) : [],
    }
  }
}
