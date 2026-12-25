<script lang="ts">
  import Heart from 'lucide-svelte/icons/heart'
  import AlbumGrid from '../components/AlbumGrid.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import TrackList from '../components/TrackList.svelte'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  const favorites = app.load(async (library) => {
    const [albums, tracks] = await Promise.all([
      library.albums({ sort: 'title', favoritesOnly: true }),
      library.tracks({ sort: 'title', favoritesOnly: true }),
    ])
    return { albums, tracks }
  })
</script>

<PageHeader title="Favorites" />
<Loadable resource={favorites} shape="rows" isEmpty={({ albums, tracks }) => albums.length + tracks.length === 0}>
  {#snippet children({ albums, tracks })}
    {#if albums.length}
      <h2 class="section-title first">Albums</h2>
      <AlbumGrid {albums} />
    {/if}
    {#if tracks.length}
      <h2 class={['section-title', { first: !albums.length }]}>Songs</h2>
      <TrackList {tracks} />
    {/if}
  {/snippet}
  {#snippet empty()}
    <Message icon={Heart} title="No favorites yet" detail="Click the heart on a song to keep it here." />
  {/snippet}
</Loadable>

<style>
  .first {
    margin-top: 6px;
  }
</style>
