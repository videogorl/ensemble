import type { CopyInfo, HideableKind } from '../contract'
import type { Section } from './cache'
import { metadata } from './details'
import { positiveBitrate, type PlexItem, type PlexServer } from './plex'

const finite = (value?: number) => Number.isFinite(value) ? value : undefined
const positive = (value?: number) => value && value > 0 ? finite(value) : undefined
const text = (value?: string) => typeof value === 'string' && value.trim() ? value : undefined

function originalFile(item: PlexItem) {
  const media = item.Media?.[0]
  const part = media?.Part?.[0]
  const stream = Array.isArray(part?.Stream) ? part.Stream.find(stream => stream?.streamType === 2) : undefined
  return {
    codec: text(stream?.codec) ?? text(media?.audioCodec) ?? text(media?.container),
    bitrate: positiveBitrate(stream?.bitrate) ?? positiveBitrate(media?.bitrate),
    sampleRate: positive(stream?.samplingRate),
    bitDepth: positive(stream?.bitDepth),
    channels: positive(stream?.channels) ?? positive(media?.audioChannels),
    size: positive(part?.size),
    path: text(part?.file),
  }
}

function albumFolder(paths: string[]) {
  const directories = paths.map(path => path.split(/[/\\]/).slice(0, -1))
  const first = directories[0]
  if (!first?.length) return
  let end = first.length
  for (const directory of directories) {
    let index = 0
    while (index < end && first[index] === directory[index]) index++
    end = index
  }
  if (!end) return
  const separator = /^[A-Z]:\\|^\\\\/i.test(paths[0]) ? '\\' : '/'
  const common = first.slice(0, end).join(separator)
  return common === '' && paths[0].startsWith('/') ? '/' : common || undefined
}

export async function copyInfo(
  kind: HideableKind,
  item: PlexItem,
  section: Section | undefined,
  source: Pick<CopyInfo, 'id' | 'account' | 'server' | 'library'>,
  serverFor: () => Promise<PlexServer>,
): Promise<CopyInfo> {
  let file: CopyInfo['file']
  if (kind === 'track') {
    file = originalFile(item)
    if (!file.codec || !file.bitrate || !file.sampleRate || !file.path) {
      try {
        const fresh = await metadata(await serverFor(), item.ratingKey!, { includeMedia: '1', includeElements: 'Media' })
        if (fresh?.Media?.length) {
          const inspected = originalFile(fresh)
          for (const key of Object.keys(inspected) as (keyof typeof inspected)[]) {
            if (inspected[key] === undefined) delete inspected[key]
          }
          file = { ...file, ...inspected }
        }
      } catch {}
    }
  }

  const tracks = kind === 'album' ? section?.tracks.filter(track => track.parentRatingKey === item.ratingKey) : undefined
  if (tracks?.length) {
    const paths = tracks.flatMap(track => text(track.Media?.[0]?.Part?.[0]?.file) ?? [])
    const path = albumFolder(paths)
    if (path) file = { path }
  }

  return {
    ...source,
    artist: kind === 'album' ? text(item.parentTitle) : text(item.originalTitle) ?? text(item.grandparentTitle),
    album: kind === 'track' ? text(item.parentTitle) : undefined,
    year: positive(item.year),
    discNumber: positive(item.parentIndex),
    trackNumber: positive(item.index),
    trackCount: kind === 'album' || kind === 'playlist' ? finite(item.leafCount) ?? tracks?.length : undefined,
    albumCount: kind === 'artist' ? section?.albums.filter(album => album.parentRatingKey === item.ratingKey).length : undefined,
    durationSeconds: kind === 'track' || kind === 'playlist' ? (positive(item.duration) ?? 0) / 1000
      : tracks?.reduce((total, track) => total + (positive(track.duration) ?? 0) / 1000, 0),
    playCount: finite(item.viewCount) ?? (kind === 'track' ? 0 : undefined),
    addedAt: positive(item.addedAt),
    modifiedAt: positive(item.updatedAt),
    lastPlayedAt: positive(item.lastViewedAt),
    file,
  }
}
