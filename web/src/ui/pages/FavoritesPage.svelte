<script lang="ts">
  import Heart from 'lucide-svelte/icons/heart'
  import type { TrackSort } from '../../lib/contract'
  import AlbumGrid from '../components/AlbumGrid.svelte'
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
  import { songSorts } from '../state/songList'

  const app = useApp()
  const view = new ListView<TrackSort>(app.router, [
    { id: 'favorited', label: 'Date Favorited', descends: true },
    ...songSorts.filter(({ id }) => id !== 'added' && id !== 'modified'),
  ])
  const favorites = app.load(async library => {
    const [albums, tracks] = await Promise.all([
      library.albums({ sort: 'title', favoritesOnly: true, genre: view.genre }),
      library.tracks({ ...view.query, favoritesOnly: true, rated: undefined }),
    ])
    return { albums, tracks }
  })
</script>

{#snippet empty()}
  <NoMatches {view} icon={Heart} title="No favorites yet" detail="Click the heart on a song to keep it here." />
{/snippet}

<PageHeader title="Favorites">
  {#snippet actions()}<SortButton {view} />{/snippet}
</PageHeader>
<ListFilters label="Filter favorites" {view} />
<Loadable resource={favorites} shape="rows" isEmpty={({ albums, tracks }) => albums.length + tracks.length === 0} {empty}>
  {#snippet children({ albums, tracks })}
    {const shownAlbums = $derived(view.matching(albums, ({ title, artist }) => [title, artist]))}
    {const songs = $derived(view.matching(tracks, ({ title, artist, album }) => [title, artist, album]))}
    {#if songs.length}
      <h2 class="section-title first">Songs</h2>
      <ListActions summary={count(songs.length, 'song')} onplay={() => app.play(songs)} onshuffle={() => app.shuffle(songs)} />
      <TrackList tracks={songs} />
    {/if}
    {#if shownAlbums.length}
      <h2 class={['section-title', { first: !songs.length }]}>Albums</h2>
      <AlbumGrid albums={shownAlbums} />
    {/if}
    {#if !songs.length && !shownAlbums.length}{@render empty()}{/if}
  {/snippet}
</Loadable>
