import type { AlbumSort } from '../../lib/contract'
import type { SortOption } from './listView.svelte'

export const albumSorts: SortOption<AlbumSort>[] = [
  { id: 'title', label: 'Title' }, { id: 'artist', label: 'Artist' },
  { id: 'year', label: 'Year', descends: true }, { id: 'added', label: 'Date Added', descends: true },
  { id: 'modified', label: 'Date Modified', descends: true }, { id: 'rating', label: 'Rating', descends: true },
  { id: 'duration', label: 'Duration', descends: true },
]
