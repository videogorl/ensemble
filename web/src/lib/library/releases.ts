import type { ReleaseFormat } from '../contract'
import { completePages, itemID, whole } from './plex'
import type { PlexServer } from './plex'

export function releaseFormat(value?: string): ReleaseFormat | undefined {
  if (typeof value !== 'string') return
  const tag = value.trim().normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()
  if (tag === 'album' || tag === 'ep' || tag === 'single') return tag
}

export async function releaseFormats(server: Pick<PlexServer, 'container'>, base: string) {
  const filters = whole(await server.container(base + '/format', { type: '9' }))
  const releases: Record<string, ReleaseFormat> = Object.create(null)
  for (const filter of filters) {
    if (typeof filter?.key !== 'string' || !filter.key || typeof filter.title !== 'string') {
      throw new Error('Plex returned incomplete release formats.')
    }
    const format = releaseFormat(filter.title)
    if (!format || format === 'album') continue
    const albums = await completePages(params => server.container(base + '/all', {
      ...params, type: '9', format: filter.key,
    }), itemID)
    for (const album of albums) releases[album.ratingKey!] = format
  }
  return releases
}
