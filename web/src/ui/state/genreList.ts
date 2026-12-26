import { ListView } from './listView.svelte'
import type { Router } from './router.svelte'
import { paths } from './paths'

export function genreList(router: Router) {
  return new ListView(router, [{ id: 'title', label: 'Title' }], paths.genres)
}
