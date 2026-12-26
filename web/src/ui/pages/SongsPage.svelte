<script lang="ts">
  import Music from 'lucide-svelte/icons/music'
  import type { TrackSort } from '../../lib/contract'
  import FavoritesFilter from '../components/FavoritesFilter.svelte'
  import ListActions from '../components/ListActions.svelte'
  import ListFilters from '../components/ListFilters.svelte'
  import Loadable from '../components/Loadable.svelte'
  import NoMatches from '../components/NoMatches.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import SortButton from '../components/SortButton.svelte'
  import SongColumns from '../components/SongColumns.svelte'
  import { songSorts } from '../state/songList'
  import TrackList from '../components/TrackList.svelte'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import { ListView } from '../state/listView.svelte'

  const app = useApp()
  const view = new ListView<TrackSort>(app.router, songSorts)
  const tracks = app.load((library) => library.tracks(view.query))
  const indexable = $derived(view.sort.id === 'title')
</script>

{#snippet noMatches()}
  <NoMatches {view} icon={Music} title="No songs yet" detail="Songs you add to your library show up here." />
{/snippet}

<PageHeader title="Songs">
  {#snippet actions()}
    <SortButton {view} {indexable} />
    <FavoritesFilter {view} />
  {/snippet}
</PageHeader>
<ListFilters label="Filter songs" {view} />
<Loadable resource={tracks} shape="rows" isEmpty={(rows) => rows.length === 0} empty={noMatches}>
  {#snippet children(all)}
    {const visible = $derived(view.matching(all, ({ title, artist, album }) => [title, artist, album]))}
    {const { rows, index } = $derived(view.sectioned(visible, indexable, row => row.title))}
    {#if rows.length}
      <ListActions summary={count(rows.length, 'song')} onplay={() => app.play(rows)} onshuffle={() => app.shuffle(rows)} />
      <SongColumns {view} />
      <TrackList tracks={rows} sections={index} />
    {:else}{@render noMatches()}{/if}
  {/snippet}
</Loadable>
