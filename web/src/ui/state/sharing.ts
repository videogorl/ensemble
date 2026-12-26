import Link from 'lucide-svelte/icons/link'
import Share from 'lucide-svelte/icons/share'
import type { AlbumRow, ArtistRow, PlaylistRow, TrackRow } from '../../lib/contract'
import type { MenuGroup, Overlays } from './overlays.svelte'

type Media = AlbumRow | ArtistRow | PlaylistRow | TrackRow

function ensembleLink(row: Media, title: string) {
  const kind = 'name' in row ? 'artist' : 'kind' in row ? 'playlist' : 'trackNumber' in row ? 'song' : 'album'
  const url = new URL('/media/v1/' + kind + '/' + encodeURIComponent(title), 'https://ensemble.videogorl.me')
  if ('artist' in row && row.artist) url.searchParams.set('artist', row.artist)
  if ('year' in row && row.year) url.searchParams.set('year', String(row.year))
  if ('kind' in row) url.searchParams.set('smart', String(row.kind === 'smart'))
  if ('trackNumber' in row) {
    if (row.album) url.searchParams.set('album', row.album)
    if (row.durationSeconds > 0) url.searchParams.set('duration', String(Math.round(row.durationSeconds)))
    url.searchParams.set('track', String(row.trackNumber))
    if (row.discNumber > 1) url.searchParams.set('disc', String(row.discNumber))
  }
  return url.href.replaceAll('+', '%20')
}

export function sharing(overlays: Overlays, row: Media): MenuGroup {
  const title = 'name' in row ? row.name : row.title
  async function share(data: ShareData, copied: string) {
    try {
      if (typeof navigator.share === 'function' && navigator.canShare?.(data) !== false) await navigator.share(data)
      else {
        await navigator.clipboard.writeText(data.url ?? data.text ?? '')
        overlays.show(copied)
      }
    } catch (error) {
      if (!(error instanceof DOMException && error.name === 'AbortError')) overlays.show('Couldn’t share this item.')
    }
  }
  const group: MenuGroup = [{
    action: 'shareEnsembleLink', label: 'Share Ensemble Link…', icon: Link,
    run: () => void share({ title, url: ensembleLink(row, title) }, 'Ensemble link copied'),
  }]
  if ('name' in row || 'kind' in row) return group
  const kind = 'trackNumber' in row ? 'Song' : 'Album'
  const text = [title, row.artist, 'trackNumber' in row ? row.album : row.year].filter(Boolean).join(' · ')
  group.push({
    action: 'shareLink', label: `Share ${kind} Details…`, icon: Share,
    run: () => void share({ title, text }, `${kind} details copied`),
  })
  return group
}
