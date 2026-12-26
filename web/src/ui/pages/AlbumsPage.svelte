<script lang="ts">
  import Disc from 'lucide-svelte/icons/disc-3'
  import type { AlbumSort } from '../../lib/contract'
  import AlbumGrid from '../components/AlbumGrid.svelte'
  import FavoritesFilter from '../components/FavoritesFilter.svelte'
  import ListFilters from '../components/ListFilters.svelte'
  import Loadable from '../components/Loadable.svelte'
  import NoMatches from '../components/NoMatches.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import SortButton from '../components/SortButton.svelte'
  import { useApp } from '../state/app.svelte'
  import { albumSorts } from '../state/albumList'
  import { ListView } from '../state/listView.svelte'

  const app = useApp()
  const view = new ListView<AlbumSort>(app.router, albumSorts)
  const albums = app.load((library) => library.albums(view.query))
  const indexable = $derived(view.sort.id === 'title' || view.sort.id === 'artist')
</script>

{#snippet noMatches()}
  <NoMatches {view} icon={Disc} title="No albums yet" detail="Albums you add to your library show up here." />
{/snippet}

<PageHeader title="Albums">
  {#snippet actions()}
    <SortButton {view} {indexable} />
    <FavoritesFilter {view} />
  {/snippet}
</PageHeader>
<ListFilters label="Filter albums" {view}>
  {#snippet extra()}
    <button
      class="chip"
      aria-pressed={view.hideSingles}
      onclick={() => view.choose({ singles: view.hideSingles ? undefined : '1' })}
    >Hide Singles</button>
  {/snippet}
</ListFilters>
<Loadable resource={albums} shape="grid" isEmpty={(rows) => rows.length === 0} empty={noMatches}>
  {#snippet children(all)}
    {const visible = $derived(view.matching(all, ({ title, artist }) => [title, artist]))}
    {const { rows, index } = $derived(view.sectioned(visible, indexable, row => view.sort.id === 'artist' ? row.artist : row.title))}
    {#if rows.length}<AlbumGrid albums={rows} sections={index} />{:else}{@render noMatches()}{/if}
  {/snippet}
</Loadable>
