import type { ArtistSort } from '../../lib/contract'
import { ListView } from './listView.svelte'
import { paths } from './paths'
import type { Router } from './router.svelte'

export const artistList = (router: Router) => new ListView<ArtistSort>(router, [
  { id: 'title', label: 'Name' },
  { id: 'added', label: 'Date Added', descends: true },
  { id: 'modified', label: 'Date Modified', descends: true },
], paths.artists)
