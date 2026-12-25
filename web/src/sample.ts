import type { Library } from './rules'

export function syntheticLibrary(): Library {
  const library: Library = { albums: [], tracks: [] }
  const titles = ['Straße', 'STRASSE', 'İstanbul', 'Istanbul', 'Ｃａｆé', 'Cafe', 'カタカナ', 'ｶﾀｶﾅ']

  for (let source = 0; source < 2; source++) {
    const sourceCompositeKey = `plex:probe:synthetic-${source}:music`
    for (let release = 0; release < 1500; release++) {
      const id = String(release + source * 1500)
      const artistName = `Artist ${release % 150}`
      const title = `${titles[(release % 4) * 2 + source]} ${release}`
      library.albums.push({
        id, key: '/library/metadata/' + id, title, artistName, albumArtist: artistName,
        year: 1980 + release % 40, trackCount: 10, rating: 0, genres: [], sourceCompositeKey,
      })
      for (let position = 1; position <= 10; position++) {
        const trackID = String(Number(id) * 10 + position)
        library.tracks.push({
          id: trackID, key: '/library/metadata/' + trackID, title: `Track ${release}.${position}`,
          artistName, albumArtistName: artistName, albumName: title, albumRatingKey: id,
          trackNumber: position, discNumber: 1, duration: 180 + position, rating: 0, playCount: 0,
          genres: [], sourceCompositeKey,
        })
      }
    }
  }

  return library
}
