import type { TrackSort } from '../../lib/contract'
import type { SortOption } from './listView.svelte'

export const songSorts: SortOption<TrackSort>[] = [
  { id: 'title', label: 'Title' }, { id: 'artist', label: 'Artist' }, { id: 'album', label: 'Album' },
  { id: 'duration', label: 'Duration', descends: true }, { id: 'added', label: 'Date Added', descends: true },
  { id: 'modified', label: 'Date Modified', descends: true }, { id: 'played', label: 'Last Played', descends: true },
  { id: 'rating', label: 'Rating', descends: true }, { id: 'plays', label: 'Play Count', descends: true },
]
