import type { PlaylistPage, TrackRow } from '../contract'

export interface SharedSong {
  title: string
  artist?: string
  album?: string
  trackNumber?: number
  discNumber?: number
  durationMs?: number
  plexServerID?: string
  plexRatingKey?: string
  appleCatalogID?: string
  appleLibraryID?: string
}

export interface SharedItem extends SharedSong {
  id: string
  addedAt: number
  position?: number
}

export interface SharedPlaylist {
  id: string
  pinID?: string
  access?: 'owner' | 'participant'
  title: string
  canEdit: boolean
  items: SharedItem[]
  favorite?: boolean
  lastPlayedAt?: number
}

export interface SharedResolution {
  id: string
  copies: string[]
  chosen?: string
}

export const sharedPlaylistPrefix = 'shared:'

export function sameCopy(a: SharedSong, b: SharedSong) {
  return (!!a.plexServerID && !!a.plexRatingKey && a.plexServerID === b.plexServerID && a.plexRatingKey === b.plexRatingKey)
    || (!!a.appleCatalogID && a.appleCatalogID === b.appleCatalogID)
    || (!!a.appleLibraryID && a.appleLibraryID === b.appleLibraryID)
}

export const hiddenIdentity = ({ pinID }: SharedPlaylist) =>
  pinID ? { kind: 'playlist' as const, itemID: pinID, sourceCompositeKey: 'cloud-playlist' } : undefined

export function isSharedPlaylistTrack(track: TrackRow) {
  return track.id.startsWith('["' + sharedPlaylistPrefix)
}

export function sharedPage(
  list: SharedPlaylist,
  ordered: SharedResolution[],
  track: (id: string, resolution: SharedResolution) => TrackRow | undefined,
): PlaylistPage {
  const items = new Map(list.items.map(item => [item.id, item]))
  const entries = ordered.map(resolution => {
    const item = items.get(resolution.id)!
    const id = JSON.stringify([list.id, resolution.id])
    const row = track(id, resolution) ?? {
      id, title: item.title, artist: item.artist, album: item.album,
      trackNumber: item.trackNumber ?? 0, discNumber: item.discNumber ?? 0,
      durationSeconds: (item.durationMs ?? 0) / 1000, favorite: false, playCount: 0,
      unplayableReason: item.appleCatalogID || item.appleLibraryID
        ? 'Apple Music playback is unavailable on the web.'
        : 'No matching track in your enabled Plex libraries.',
    }
    return { entryID: item.id, track: row }
  })
  return {
    playlist: {
      id: list.id, title: list.title, kind: 'shared', canEdit: list.canEdit, sharedAccess: list.access,
      pinTargets: list.pinID ? [{ id: list.pinID, sourceCompositeKey: '', type: 'playlist', title: list.title }] : undefined,
      lastPlayedAt: list.lastPlayedAt, trackCount: entries.length, artwork: entries.find(entry => entry.track.artwork)?.track.artwork,
      durationSeconds: entries.reduce((total, entry) => total + entry.track.durationSeconds, 0),
    },
    entries,
  }
}
