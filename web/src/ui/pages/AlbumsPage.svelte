<script lang="ts">
  import Disc from 'lucide-svelte/icons/disc-3'
  import type { AlbumSort } from '../../lib/contract'
  import AlbumGrid from '../components/AlbumGrid.svelte'
  import FavoritesFilter from '../components/FavoritesFilter.svelte'
  import GenreChips from '../components/GenreChips.svelte'
  import Loadable from '../components/Loadable.svelte'
  import NoMatches from '../components/NoMatches.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import SortButton from '../components/SortButton.svelte'
  import { useApp } from '../state/app.svelte'
  import { readListQuery, type SortOption } from '../state/listQuery'

  const sorts: SortOption<AlbumSort>[] = [
    { id: 'title', label: 'Title' },
    { id: 'artist', label: 'Artist' },
    { id: 'year', label: 'Year', newestFirst: true },
    { id: 'added', label: 'Recently Added', newestFirst: true },
  ]
  const app = useApp()
  const view = $derived(readListQuery(app.router.query, sorts))
  const albums = app.load((library) => library.albums(view.query))
</script>

<PageHeader title="Albums">
  {#snippet actions()}
    <SortButton options={sorts} selected={view.query.sort} reversed={view.reversed} />
    <FavoritesFilter />
  {/snippet}
</PageHeader>
<GenreChips />
<Loadable resource={albums} shape="grid" isEmpty={(rows) => rows.length === 0}>
  {#snippet children(rows)}<AlbumGrid albums={rows} />{/snippet}
  {#snippet empty()}
    <NoMatches filtered={view.filtered} icon={Disc} title="No albums yet" detail="Albums you add to your library show up here." />
  {/snippet}
</Loadable>
