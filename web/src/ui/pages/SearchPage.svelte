<script lang="ts">
  import Search from 'lucide-svelte/icons/search'
  import AlbumGrid from '../components/AlbumGrid.svelte'
  import ArtistGrid from '../components/ArtistGrid.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import PlaylistGrid from '../components/PlaylistGrid.svelte'
  import SearchField from '../components/SearchField.svelte'
  import TrackList from '../components/TrackList.svelte'
  import type { SearchResults } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'

  const cardsShown = 12
  const nothing: SearchResults = { artists: [], albums: [], tracks: [], playlists: [] }
  const app = useApp()
  const text = $derived(app.router.query.get('q') ?? '')
  const results = app.load((library) => (text ? library.search(text) : Promise.resolve(nothing)))
</script>

<PageHeader title="Search" />
<SearchField
  label="Artists, albums, songs and playlists"
  value={text}
  onsearch={(value) => app.router.setQuery({ q: value })}
/>
<Loadable
  resource={results}
  shape="rows"
  isEmpty={({ artists, albums, tracks, playlists }) =>
    artists.length + albums.length + tracks.length + playlists.length === 0}
>
  {#snippet children({ artists, albums, tracks, playlists })}
    {#if artists.length}
      <h2 class="section-title">Artists</h2>
      <ArtistGrid artists={artists.slice(0, cardsShown)} />
    {/if}
    {#if albums.length}
      <h2 class="section-title">Albums</h2>
      <AlbumGrid albums={albums.slice(0, cardsShown)} />
    {/if}
    {#if playlists.length}
      <h2 class="section-title">Playlists</h2>
      <PlaylistGrid playlists={playlists.slice(0, cardsShown)} />
    {/if}
    {#if tracks.length}
      <h2 class="section-title">Songs</h2>
      <TrackList {tracks} onplay={(index) => app.play([tracks[index]])} />
    {/if}
  {/snippet}
  {#snippet empty()}
    {#if text}
      <Message icon={Search} title="No results for “{text}”" detail="Check the spelling or try fewer words." />
    {:else}
      <Message icon={Search} title="Find something to play" detail="Search by artist, album, song or playlist." />
    {/if}
  {/snippet}
</Loadable>
