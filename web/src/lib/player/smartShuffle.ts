import type { TrackRow } from '../contract'
import type { OrderTracks } from './queue'

type Neighbours = Record<string, Record<string, number>>
const comparable = (text?: string) => text?.normalize('NFC').toLowerCase()
const song = (track: TrackRow) => ({
  id: track.id,
  artist: comparable(track.artist),
  album: track.album ? comparable(`${track.artist ?? ''}|${track.album}`) : undefined,
  genres: new Set(track.genres?.map(comparable)),
})

function distance(first: ReturnType<typeof song>, second: ReturnType<typeof song>, neighbours: Neighbours) {
  const artist = first.artist && first.artist === second.artist
  const album = first.album && first.album === second.album
  const known = neighbours[first.id]?.[second.id] ?? neighbours[second.id]?.[first.id]
  const sonic = known === undefined ? 1.5 : 1.5 * Math.min(1, Math.max(0, known) / 0.45)
  const genre = !first.genres.size || !second.genres.size ? 0.5
    : [...first.genres].some(value => second.genres.has(value)) ? 0 : 1
  return (album ? 12 : artist ? 6 : 0) + sonic + genre
}

export function smartOrder(neighbours: Neighbours = {}): OrderTracks {
  return (entries, random, lead) => {
    const kept = entries.filter(entry => entry.track.rating !== 'disliked')
    const pending = (kept.length ? kept : entries).map(entry => ({ entry, song: song(entry.track) }))
    const result = []
    let previous = lead && song(lead.track)
    const swap = (a: number, b: number) => {
      const value = pending[a]
      pending[a] = pending[b]
      pending[b] = value
    }
    while (pending.length) {
      const size = Math.min(48, pending.length)
      let bestIndex = 0
      let bestDistance = Infinity
      for (let i = 0; i < size; i++) {
        swap(i, i + Math.floor(random() * (pending.length - i)))
        if (!previous) break
        const score = distance(previous, pending[i].song, neighbours) + 0.2 * random()
        if (score < bestDistance) {
          bestIndex = i
          bestDistance = score
        }
      }
      swap(bestIndex, pending.length - 1)
      const next = pending.pop()!
      result.push(next.entry)
      previous = next.song
    }
    return result
  }
}
