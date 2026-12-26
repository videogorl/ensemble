import type { TrackRow } from '../contract'

export function tracksByAlbum(
  a: TrackRow, b: TrackRow, compare: (left: string, right: string) => number, descending = false,
) {
  const group = compare(a.album ?? '', b.album ?? '')
    || compare(a.albumID ?? a.artist ?? '', b.albumID ?? b.artist ?? '')
  return (descending ? -group : group) || a.discNumber - b.discNumber || a.trackNumber - b.trackNumber
}
