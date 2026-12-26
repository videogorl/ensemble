import type { AlbumRow, ArtistRow, GenreRow, LyricLine, PlaylistEntry, PlaylistRow, TrackRow } from '../contract'

const artistNames = [
  'Marrow & Pine', 'Yuna Ohara', 'The Overpass', 'Ivo Lind', 'Clementine Rao', 'Hollow Coast', 'Bram Keller',
  'Dot Matrix Club', 'Wren Hollis', 'Fern Avenue', 'Ada Quill', 'Prime Meridian', 'Åsa Nordby', 'Little Harbour',
  'Tomas Vell', 'Paper Weather', 'The Slow Elevators', 'Mirela Stan', 'Copper Lantern', 'Odd Numbers', 'Juniper Vale',
  'Night Swimming Team', 'Rosa Delmar', 'Velvet Antenna', 'Kestrel', 'North of Nowhere', 'Glasshouse Choir',
  'Emil & the Orchard', 'Saturday Machine', 'Pilar Wynn', 'Low Ceiling', 'The Correspondents’ Ball', 'Hana Brook',
  'Tin Roof Quartet', 'Soft Geometry', 'Leander Fox', 'Post Office Blue', 'Marigold Static', 'The Understudies',
  'Ferryman’s Daughter',
]
const genreNames = ['Ambient', 'Classical', 'Electronic', 'Folk', 'Hip-Hop', 'Indie Rock', 'Jazz', 'Pop', 'Soul', 'Soundtrack']
const openers = [
  'Paper', 'Second', 'Quiet', 'Static', 'Violet', 'Borrowed', 'Northern', 'Hollow', 'Electric', 'Slow', 'Golden', 'Broken',
  'Distant', 'Midnight', 'Early', 'Painted', 'Silver', 'Unsent', 'Winter', 'Open',
]
const closers = [
  'Lanterns', 'Summer', 'Garden', 'Hour', 'Signals', 'Rooms', 'Letters', 'Harbour', 'Machines', 'Weather', 'Gardens',
  'Maps', 'Windows', 'Tides', 'Neighbours', 'Highway', 'Orchard', 'Radio', 'Satellites', 'Mornings', 'Staircase', 'Bells',
]
const phrases = [
  'Someone Else’s Weather', 'The Ferry Back', 'Two Hours of Daylight', 'Marlin Street', 'Call Me When You Land',
  'Half a Map', 'Everything We Left in the Car', 'Tell the Others', 'Before the Rain', 'Not Quite Home',
]
const places = [
  'the Station', 'Marlow Bay', 'the Top Floor', 'Dusk', 'the Border', 'the Old Pier', 'Closing Time', 'Sea Level',
  'the Back Row', 'Half Speed', 'the Corner Shop', 'Low Water', 'the Observatory', 'First Light', 'Platform Nine',
]
const pairedAlbums: [string, number, number][] = [
  ['Low Tide Radio', 0, 2021], ['Paper Lanterns', 1, 2018], ['Night Bus', 2, 2023], ['Greenhouse', 3, 2016],
  ['Second Summer', 4, 2020], ['Static Garden', 5, 2019], ['Salt', 6, 2014], ['Carousel', 7, 2022],
  ['Atlas of Rooms', 8, 2017], ['Good Neighbours', 9, 2015], ['Undertow', 0, 2024], ['Kitchen Songs', 10, 2013],
  ['Long Division', 11, 2020], ['Violet Hour', 1, 2021], ['Field Notes', 3, 2012],
]
const albumCount = 400
const boxSetEvery = 20
const trackTotal = 19_900
const day = 86_400
const newestAddition = Date.UTC(2026, 11, 20) / 1000

export interface Catalog {
  artists: ArtistRow[]
  albums: AlbumRow[]
  tracks: TrackRow[]
  genres: GenreRow[]
  playlists: { row: PlaylistRow; entries: PlaylistEntry[] }[]
}

function sequence(seed: number) {
  let value = seed
  return (limit: number) => {
    value = (value * 1_103_515_245 + 12_345) % 2_147_483_648
    return Math.floor((value / 2_147_483_648) * limit)
  }
}

const pair = (pick: (limit: number) => number) => `${openers[pick(openers.length)]} ${closers[pick(closers.length)]}`

function songTitle(pick: (limit: number) => number) {
  const kind = pick(10)
  if (kind === 0) return phrases[pick(phrases.length)]
  if (kind < 4) return pair(pick)
  return `${pair(pick)} at ${places[pick(places.length)]}`
}

export const genreID = (name: string) => `genre-${name.toLowerCase()}`

export function buildCatalog(): Catalog {
  const pick = sequence(42)
  const boxSets = albumCount / boxSetEvery
  const boxSetSize = 720

  const albums = Array.from({ length: albumCount }, (_, index): AlbumRow => {
    const [title, artist, year] = pairedAlbums[index] ?? [pair(pick), pick(artistNames.length), 1968 + pick(58)]
    const boxSet = index % boxSetEvery === boxSetEvery - 1
    return {
      id: `album-${index}`,
      title: boxSet ? `${title}: The Complete Sessions` : title,
      artist: artistNames[artist],
      artistID: `artist-${artist}`,
      year,
      genres: [genreNames[(artist * 3) % genreNames.length]],
      artwork: index % 37 === 36 ? undefined : `cover:${index}`,
      trackCount: 0,
      releaseFormat: boxSet ? 'album' : index === 10 || index % 17 === 2 ? 'single' : index % 11 === 3 ? 'ep' : 'album',
      favorite: index % 11 === 2,
      rating: index % 11 === 2 ? 'favorite' : index % 13 === 4 ? 'disliked' : 'unrated',
      userRating: index % 11 === 2 ? 10 : index % 13 === 4 ? 2 : index % 13 === 6 ? 6 : 0,
      modifiedAt: newestAddition - ((index * 17) % 270) * day,
      addedAt: newestAddition - ((index * 53) % 1_500) * day,
    }
  })

  const singles = albums.filter(album => album.releaseFormat === 'single').length
  const eps = albums.filter(album => album.releaseFormat === 'ep').length
  const regularTracks = trackTotal - boxSets * boxSetSize - singles - eps * 4
  const regularAlbums = albumCount - boxSets - singles - eps
  const share = Math.floor(regularTracks / regularAlbums)
  let regularIndex = 0
  const tracks = albums.flatMap((album, albumIndex) => {
    const boxSet = albumIndex % boxSetEvery === boxSetEvery - 1
    const count = boxSet ? boxSetSize : album.releaseFormat === 'single' ? 1 : album.releaseFormat === 'ep' ? 4
      : share + (regularIndex++ < regularTracks % regularAlbums ? 1 : 0)
    album.trackCount = count
    return Array.from({ length: count }, (_, index): TrackRow => {
      const guest = index % 9 === 5 ? pick(artistNames.length) : undefined
      const title = songTitle(pick)
      const durationSeconds = 95 + pick(290)
      const favorite = pick(40) === 0
      return {
        id: `track-${albumIndex}-${index}`,
        title,
        artist: guest === undefined ? album.artist : `${album.artist} & ${artistNames[guest]}`,
        artistID: album.artistID,
        album: album.title,
        albumID: album.id,
        artwork: album.artwork,
        discNumber: boxSet ? Math.floor(index / 24) + 1 : 1,
        trackNumber: boxSet ? (index % 24) + 1 : index + 1,
        durationSeconds,
        favorite,
        rating: favorite ? 'favorite' : (albumIndex + index) % 23 === 0 ? 'disliked' : 'unrated',
        userRating: favorite ? 10 : (albumIndex + index) % 23 === 0 ? 2 : 0,
        modifiedAt: newestAddition - ((albumIndex + index * 7) % 190) * day,
        lastPlayedAt: newestAddition - ((albumIndex + index * 11) % 60) * day,
        playCount: pick(60),
        addedAt: album.addedAt,
        unplayableReason: albumIndex % 13 === 1 && index === 3 ? 'Only in Apple Music' : undefined,
      }
    })
  })

  for (const track of tracks) {
    const album = albums[Number(track.albumID?.slice(6))]
    if (album) album.durationSeconds = (album.durationSeconds ?? 0) + track.durationSeconds
  }

  const artists = artistNames.map(
    (name, index): ArtistRow => ({
      id: `artist-${index}`,
      name,
      artwork: index % 12 === 11 ? undefined : `cover:${index * 5 + 2}`,
      addedAt: newestAddition - index * day,
      modifiedAt: newestAddition - ((index * 17) % 200) * day,
      albumCount: albums.filter((album) => album.artistID === `artist-${index}`).length,
    }),
  )

  const genres = genreNames
    .map((name) => ({ id: genreID(name), name, albumCount: albums.filter((album) => album.genres.includes(name)).length }))
    .filter((genre) => genre.albumCount > 0)

  const playlist = (index: number, title: string, count: number, details: Partial<PlaylistRow> = {}) => {
    const entries = Array.from({ length: count }, (_, position): PlaylistEntry => {
      const track = tracks[(index * 997 + position * 131) % tracks.length]
      const missing = details.kind === 'shared' && position === 5
      return {
        entryID: `playlist-${index}-entry-${position}`,
        track: missing ? { ...track, id: `missing-${index}`, unplayableReason: 'Only in Apple Music' } : track,
      }
    })
    const row: PlaylistRow = {
      id: `playlist-${index}`,
      title,
      kind: 'plex',
      trackCount: count,
      addedAt: Math.floor(Date.now() / 1000) - index * 86_400,
      modifiedAt: Math.floor(Date.now() / 1000) - index * 43_200,
      durationSeconds: entries.reduce((sum, entry) => sum + entry.track.durationSeconds, 0),
      artwork: entries[0]?.track.artwork,
      canEdit: false,
      ...details,
    }
    if (row.kind === 'shared') row.sharedAccess = index === 1 ? 'participant' : 'owner'
    else {
      row.canEdit = row.kind === 'plex'
      row.plexCopies = [{ id: row.id, serverKey: 'plex:robin:home', canEdit: row.canEdit }]
      if (row.canEdit) for (const entry of entries) entry.plex = { playlistID: row.id, itemID: entry.entryID }
    }
    return { row, entries }
  }

  const playlists = [
    playlist(1, 'Road Trip', 24, { kind: 'shared', otherOwnerName: 'Sam', canEdit: true }),
    playlist(2, 'Sunday Cooking', 38),
    playlist(3, 'Focus', 112),
    playlist(4, 'Loud', 61),
    playlist(5, 'Recently Added', 100, { kind: 'smart' }),
    playlist(6, 'Never Played', 250, { kind: 'smart' }),
    playlist(7, 'Songs for the Long Way Round the Lake in Late October', 17),
    playlist(8, 'Birthday Ideas', 0, { kind: 'shared', otherOwnerName: 'Sam', canEdit: true }),
  ]

  for (const album of albums) album.pinTargets = [{
    id: album.id, title: album.title, type: 'album', sourceCompositeKey: 'plex:robin:home:music',
  }]
  for (const artist of artists) artist.pinTargets = [{
    id: artist.id, title: artist.name, type: 'artist', sourceCompositeKey: 'plex:robin:home:music',
  }]
  for (const { row } of playlists) row.pinTargets = [{
    id: row.id, title: row.title, type: 'playlist', sourceCompositeKey: row.kind === 'shared' ? '' : 'plex:robin:home',
  }]
  for (const row of [...artists, ...albums, ...tracks]) {
    if (!('unplayableReason' in row && row.unplayableReason)) row.playlistServerKey = 'plex:robin:home'
  }
  return { artists, albums, tracks, genres, playlists }
}

const verse = [
  'We left the kitchen light on for the moths',
  'You said the road would wait',
  'I counted every window on the harbour',
  'And all of them were late',
  'Someone else’s weather',
  'Rolling in on borrowed time',
  'Someone else’s weather',
  'Never quite as bad as mine',
  'The ferry folds the evening into halves',
  'We take the smaller part',
  'You draw a map of everywhere we stopped',
  'And tear it at the start',
  'Leave the radio on low',
  'Let the tide decide',
  'Leave the radio on low',
  'I’ll be on the other side',
]

export function sampleLyrics(track: TrackRow): LyricLine[] {
  if (track.trackNumber % 4 === 0) return []
  if (track.trackNumber % 4 === 2) return verse.map((text) => ({ text }))
  const spacing = (track.durationSeconds - 12) / verse.length
  return verse.map((text, index) => ({ text, startSeconds: 6 + index * spacing }))
}
