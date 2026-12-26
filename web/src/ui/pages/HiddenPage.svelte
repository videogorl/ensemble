<script lang="ts">
  import EyeOff from 'lucide-svelte/icons/eye-off'
  import AlbumGrid from '../components/AlbumGrid.svelte'
  import ArtistGrid from '../components/ArtistGrid.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import PlaylistGrid from '../components/PlaylistGrid.svelte'
  import TrackList from '../components/TrackList.svelte'
  import { useApp } from '../state/app.svelte'

  const hidden = useApp().load((library) => library.hidden())
</script>

<PageHeader title="Hidden" />
<Loadable
  resource={hidden}
  shape="grid"
  isEmpty={({ artists, albums, tracks, playlists }) => artists.length + albums.length + tracks.length + playlists.length === 0}
>
  {#snippet children({ artists, albums, tracks, playlists })}
    <p class="dim">These stay out of your library. To bring one back, choose Unhide from its ⋯ menu.</p>
    {#if playlists.length}
      <h2 class="section-title">Playlists</h2>
      <PlaylistGrid {playlists} />
    {/if}
    {#if artists.length}
      <h2 class="section-title">Artists</h2>
      <ArtistGrid {artists} hidden />
    {/if}
    {#if albums.length}
      <h2 class="section-title">Albums</h2>
      <AlbumGrid {albums} hidden />
    {/if}
    {#if tracks.length}
      <h2 class="section-title">Songs</h2>
      <TrackList {tracks} hidden />
    {/if}
  {/snippet}
  {#snippet empty()}
    <Message icon={EyeOff} title="Nothing is hidden" detail="Choose Hide from the ⋯ menu to keep something out of your library." />
  {/snippet}
</Loadable>
