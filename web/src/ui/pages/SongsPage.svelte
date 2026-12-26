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
  import TrackList from '../components/TrackList.svelte'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import { ListView } from '../state/listView.svelte'

  const app = useApp()
  const view = new ListView<TrackSort | 'duration'>(app.router, [
    { id: 'title', label: 'Title' },
    { id: 'artist', label: 'Artist' },
    { id: 'album', label: 'Album' },
    { id: 'duration', label: 'Duration', descends: true },
    { id: 'added', label: 'Date Added', descends: true },
    { id: 'plays', label: 'Play Count', descends: true },
  ])
  const tracks = app.load(async (library) => {
    const { sort, ...query } = view.query
    if (sort !== 'duration') return library.tracks({ ...query, sort })
    const rows = await library.tracks({ ...query, sort: 'title', descending: false })
    const direction = query.descending ? -1 : 1
    return rows.toSorted((a, b) => (a.durationSeconds - b.durationSeconds) * direction)
  })
</script>

{#snippet noMatches()}
  <NoMatches {view} icon={Music} title="No songs yet" detail="Songs you add to your library show up here." />
{/snippet}

<PageHeader title="Songs">
  {#snippet actions()}
    <SortButton {view} />
    <FavoritesFilter {view} />
  {/snippet}
</PageHeader>
<ListFilters label="Filter songs" {view} />
<Loadable resource={tracks} shape="rows" isEmpty={(rows) => rows.length === 0} empty={noMatches}>
  {#snippet children(all)}
    {const rows = $derived(view.matching(all, ({ title, artist, album }) => [title, artist, album]))}
    {#if rows.length}
      <ListActions summary={count(rows.length, 'song')} onplay={() => app.play(rows)} onshuffle={() => app.shuffle(rows)} />
      <TrackList tracks={rows} />
    {:else}{@render noMatches()}{/if}
  {/snippet}
</Loadable>
