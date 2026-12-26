<script lang="ts">
  import Search from 'lucide-svelte/icons/search'
  import { onDestroy } from 'svelte'
  import { MediaQuery } from 'svelte/reactivity'
  import type { SearchResults } from '../../lib/contract'
  import AlbumGrid from '../components/AlbumGrid.svelte'
  import ArtistGrid from '../components/ArtistGrid.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Moods from '../components/Moods.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import PlaylistGrid from '../components/PlaylistGrid.svelte'
  import RecentSearches from '../components/RecentSearches.svelte'
  import SearchField from '../components/SearchField.svelte'
  import TrackList from '../components/TrackList.svelte'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import { paths } from '../state/paths'

  const settledMilliseconds = 1_500
  const songsShown = 5
  const sections = [
    { id: 'artists', title: 'Artists' },
    { id: 'albums', title: 'Albums' },
    { id: 'playlists', title: 'Playlists' },
    { id: 'tracks', title: 'Songs' },
  ] as const
  const nothing: SearchResults = { artists: [], albums: [], tracks: [], playlists: [] }

  const app = useApp()
  const compact = new MediaQuery('(max-width: 767px)')
  const cardsShown = $derived(compact.current ? 4 : 10)
  const text = $derived(app.router.query.get('q') ?? '')
  const expanded = $derived(sections.find(({ id }) => id === app.router.query.get('show')))
  const searchPath = $derived(`${paths.search}?q=${encodeURIComponent(text)}`)
  const results = app.load(async (library) => {
    const searched = text
    return { searched, found: searched ? await library.search(searched) : nothing }
  })

  const isEmpty = ({ found }: { found: SearchResults }) => sections.every(({ id }) => !found[id].length)
  let unsaved: string | undefined

  function remember() {
    if (unsaved) app.recentSearches.add(unsaved)
    unsaved = undefined
  }

  $effect(() => {
    const value = results.value
    unsaved = value && value.searched === text && !isEmpty(value) ? text : undefined
    const timer = setTimeout(remember, settledMilliseconds)
    return () => clearTimeout(timer)
  })
  onDestroy(remember)

  $effect(() => {
    if (!text) void app.router.contentReady()
  })
</script>

{#snippet rows(id: (typeof sections)[number]['id'], found: SearchResults, limit = Infinity)}
  {#if id === 'artists'}
    <ArtistGrid artists={found.artists.slice(0, limit)} />
  {:else if id === 'albums'}
    <AlbumGrid albums={found.albums.slice(0, limit)} />
  {:else if id === 'playlists'}
    <PlaylistGrid playlists={found.playlists.slice(0, limit)} />
  {:else}
    <TrackList tracks={found.tracks.slice(0, limit)} playsAlone />
  {/if}
{/snippet}

{#if expanded}
  <PageHeader title={expanded.title} backTo={searchPath} />
{:else}
  <PageHeader title="Search" />
  <SearchField autofocus label="Search your library" value={text} onsearch={(value) => app.router.setQuery({ q: value })} />
{/if}
{#if text}
  <Loadable resource={results} shape="rows" {isEmpty}>
    {#snippet children({ found, searched })}
      {#if expanded}
        <p class="dim summary">{count(found[expanded.id].length, 'result')} for “{searched}”</p>
        {@render rows(expanded.id, found)}
      {:else}
        {#each sections as { id, title } (id)}
          {const total = $derived(found[id].length)}
          {const limit = $derived(id === 'tracks' ? songsShown : cardsShown)}
          {#if total}
            <div class="heading">
              <h2 class="section-title">{title} ({total.toLocaleString()})</h2>
              {#if total > limit}
                <a class="text-button" href="{searchPath}&show={id}">Show All<span class="visually-hidden"> {title}</span></a>
              {/if}
            </div>
            {@render rows(id, found, limit)}
          {/if}
        {/each}
      {/if}
    {/snippet}
    {#snippet empty()}
      <Message icon={Search} title="No results for “{text}”" detail="Check the spelling or try fewer words." />
    {/snippet}
  </Loadable>
{:else if app.recentSearches.all.length}
  <RecentSearches />
{:else}
  <Message icon={Search} title="Find something to play" detail="Search by artist, album, song or playlist." />
{/if}

{#if !text}<Moods />{/if}

<style>
  .heading {
    display: flex;
    gap: 12px;
    align-items: baseline;
    justify-content: space-between;
  }

  .summary {
    margin-bottom: 14px;
  }
</style>
