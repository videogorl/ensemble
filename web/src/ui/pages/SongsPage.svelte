<script lang="ts">
  import Music from 'lucide-svelte/icons/music'
  import Play from 'lucide-svelte/icons/play'
  import Shuffle from 'lucide-svelte/icons/shuffle'
  import type { TrackSort } from '../../lib/contract'
  import FavoritesFilter from '../components/FavoritesFilter.svelte'
  import GenreChips from '../components/GenreChips.svelte'
  import Loadable from '../components/Loadable.svelte'
  import NoMatches from '../components/NoMatches.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import SortButton from '../components/SortButton.svelte'
  import TrackList from '../components/TrackList.svelte'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import { readListQuery, type SortOption } from '../state/listQuery'

  const sorts: SortOption<TrackSort>[] = [
    { id: 'title', label: 'Title' },
    { id: 'artist', label: 'Artist' },
    { id: 'album', label: 'Album' },
    { id: 'added', label: 'Recently Added', newestFirst: true },
    { id: 'plays', label: 'Most Played', newestFirst: true },
  ]
  const app = useApp()
  const view = $derived(readListQuery(app.router.query, sorts))
  const tracks = app.load((library) => library.tracks(view.query))
</script>

<PageHeader title="Songs">
  {#snippet actions()}
    <SortButton options={sorts} selected={view.query.sort} reversed={view.reversed} />
    <FavoritesFilter />
  {/snippet}
</PageHeader>
<GenreChips />
<Loadable resource={tracks} shape="rows" isEmpty={(rows) => rows.length === 0}>
  {#snippet children(rows)}
    <div class="actions">
      <button class="pill primary" onclick={() => app.play(rows)}><Play size={15} fill="currentColor" />Play</button>
      <button class="pill" onclick={() => app.shuffle(rows)}><Shuffle size={15} />Shuffle</button>
      <span class="dim">{count(rows.length, 'song')}</span>
    </div>
    <TrackList tracks={rows} />
  {/snippet}
  {#snippet empty()}
    <NoMatches filtered={view.filtered} icon={Music} title="No songs yet" detail="Songs you add to your library show up here." />
  {/snippet}
</Loadable>

<style>
  .actions {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    align-items: center;
    margin-bottom: 14px;
  }

  .dim {
    margin-left: auto;
    white-space: nowrap;
  }

  @media (max-width: 380px) {
    .pill {
      padding: 0 14px;
    }

    .dim {
      font-size: var(--text-small);
    }
  }
</style>
