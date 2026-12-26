<script module lang="ts">
  const places = new Map<BrowseSection, { scrollTop: number; selectedID?: string }>()
</script>

<script lang="ts">
  import Plus from 'lucide-svelte/icons/plus'
  import Users from 'lucide-svelte/icons/users'
  import { untrack, type Snippet } from 'svelte'
  import type { ArtworkRef, Library } from '../../lib/contract'
  import { artistList } from '../state/artistList'
  import { useApp, type BrowseSection } from '../state/app.svelte'
  import { count } from '../state/format'
  import type { MenuGroup } from '../state/overlays.svelte'
  import { paths } from '../state/paths'
  import Artwork from './Artwork.svelte'
  import Collection from './Collection.svelte'
  import { artists, genres, playlists } from './destinations'
  import FavoritesFilter from './FavoritesFilter.svelte'
  import SearchField from './SearchField.svelte'
  import { genreList } from '../state/genreList'
  import { playlistGrouping, playlistList, playlistSections } from '../state/playlistList'
  import SortButton from './SortButton.svelte'
  import Loadable from './Loadable.svelte'
  import Message from './Message.svelte'
  import OpenSharedLink from './OpenSharedLink.svelte'
  import PageHeader from './PageHeader.svelte'

  interface Row {
    groupID?: string
    groupTitle?: string
    id: string
    href: string
    title: string
    subtitle?: string
    artwork?: ArtworkRef
    shared?: boolean
    menu?: () => MenuGroup[]
  }

  let { section, selectedID, detail }: { section: BrowseSection; selectedID?: string; detail: Snippet } = $props()
  const app = useApp()
  const artistView = artistList(app.router)
  const genreView = genreList(app.router)
  const playlistView = playlistList(app.router)
  const view = $derived(section === 'artists' ? artistView : section === 'genres' ? genreView : playlistView)

  const lists = {
    artists: {
      ...artists,
      prompt: 'Select an Artist',
      absent: 'Artists appear once your library has music.',
      read: async (library: Library): Promise<Row[]> => {
        void artistView.text
        return artistView.matching(await library.artists(artistView.query), artist => [artist.name]).map(artist => ({
          ...artist, href: paths.artist(artist.id), title: artist.name, menu: () => app.artistMenu(artist),
        }))
      },
    },
    genres: {
      ...genres,
      prompt: 'Select a Genre',
      absent: 'Genres come from the albums in your library.',
      read: async (library: Library): Promise<Row[]> => {
        const descending = genreView.reversed
        const text = genreView.text
        const rows = await library.genres()
        const visible = text ? genreView.matching(rows, genre => [genre.name]) : rows
        return (descending ? visible.toReversed() : visible)
          .map(({ id, name }) => ({ id, href: paths.genre(id), title: name }))
      },
    },
    playlists: {
      ...playlists,
      prompt: 'Select a Playlist',
      absent: 'Playlists you make in Plex or share with someone show up here.',
      read: async (library: Library): Promise<Row[]> => {
        void [playlistView.text, playlistView.query, playlistView.group]
        const groups = playlistSections(await library.playlists(), playlistView)
        return groups.flatMap(({ id, title, rows }) => rows.map(playlist => ({
          ...playlist,
          groupID: id, groupTitle: title,
          href: paths.playlist(playlist.id),
          subtitle: count(playlist.trackCount, 'song'),
          shared: playlist.kind === 'shared',
          menu: () => app.playlistMenu(playlist),
        })))
      },
    },
  }

  const list = $derived(lists[section])
  const rows = app.load((library) => list.read(library))
  const rowHeight = $derived(section === 'genres' ? 40 : 54)
  let scroller = $state<HTMLElement>()
  let collections = $state<Record<string, ReturnType<typeof Collection<Row>> | undefined>>({})
  const indexable = $derived(section === 'artists' && artistView.sort.id === 'title')
  const visible = $derived(artistView.sectioned(rows.value ?? [], indexable, row => row.title))
  const groups = $derived(Map.groupBy(visible.rows, row => row.groupID ?? 'all'))

  function showSelection(id?: string) {
    const group = [...groups].find(([, rows]) => rows.some(row => row.id === id))
    if (!group || !scroller) return
    const [key, rows] = group
    const collection = collections[key]
    const root = scroller.querySelector(`[data-group="${CSS.escape(key)}"] .collection`)
    if (!collection || !root) return
    const top = root.getBoundingClientRect().top - scroller.getBoundingClientRect().top + scroller.scrollTop
      + collection.offsetOf(rows.findIndex(row => row.id === id))
    const { scrollTop, clientHeight } = scroller
    if (top < scrollTop || top > scrollTop + clientHeight * 0.75) scroller.scrollTop = top - clientHeight / 3
  }

  function rememberPlace() {
    if (scroller) places.set(section, { scrollTop: scroller.scrollTop, selectedID })
  }

  $effect(() => {
    if (!scroller || !Object.values(collections).some(Boolean)) return
    const place = places.get(section)
    if (place) scroller.scrollTop = place.scrollTop
    if (!place || place.selectedID !== selectedID) untrack(() => showSelection(selectedID))
    rememberPlace()
  })
</script>

<div class="columns">
  <section
    class="list"
    aria-label={list.title}
    data-keeps-focus
    bind:this={scroller}
    onscroll={rememberPlace}
  >
    <header>
      <svelte:element this={selectedID ? 'h2' : 'h1'} class="title truncate" tabindex="-1">{list.title}</svelte:element>
      {#if section === 'playlists'}
        <SortButton view={playlistView} grouping={playlistGrouping} />
        <OpenSharedLink />
        {#if app.canCreatePlaylist}
          <button class="icon-button" aria-label="New Playlist" title="New Playlist" onclick={() => app.newPlaylist()}><Plus size={18} /></button>
        {/if}
      {/if}
      {#if section === 'genres'}<SortButton view={genreView} />{/if}
      {#if section === 'artists'}<SortButton view={artistView} {indexable} /><FavoritesFilter view={artistView} />{/if}
    </header>
    <div class="filter"><SearchField label={`Filter ${section}`} value={view.text} onsearch={filter => view.choose({ filter })} /></div>
    <Loadable resource={rows} shape="rows" isEmpty={(value) => value.length === 0} settlesPage={!selectedID}>
      {#snippet children(_value)}
        {#each groups as [key, rows] (key)}
          {const title = $derived(rows[0]?.groupTitle)}
          <div data-group={key}>
            {#if title}<h2 class="group-title">{title}</h2>{/if}
            <Collection sections={visible.index} bind:this={collections[key]} items={rows} label={title ?? list.title} key={(row) => row.id} cellHeight={() => rowHeight}>
              {#snippet cell(row, _index, tabindex)}
                <a
                  class={['row', { selected: row.id === selectedID }]}
                  href={row.href}
                  data-primary
                  {tabindex}
                  aria-current={row.id === selectedID ? 'page' : undefined}
                  oncontextmenu={(event) => row.menu && app.overlays.openMenu(event, row.title, row.menu())}
                >
                  {#if section !== 'genres'}
                    <span class="cover"><Artwork artwork={row.artwork} size={40} round={section === 'artists'} /></span>
                  {/if}
                  <span class="text">
                    <span class="truncate">{row.title}</span>
                    {#if row.subtitle}<span class="subtitle truncate">{row.subtitle}</span>{/if}
                  </span>
                  {#if row.shared}<Users class="shared" size={14} aria-label="Shared" />{/if}
                </a>
              {/snippet}
            </Collection>
          </div>
        {/each}
      {/snippet}
      {#snippet empty()}
        {#if view.filtered}
          <Message icon={list.icon} title={`No matching ${section}`}>
            <button class="pill" onclick={() => view.clearFilters()}>Clear Filters</button>
          </Message>
        {:else}
          <Message icon={list.icon} title="No {list.title}" detail={list.absent} />
        {/if}
      {/snippet}
    </Loadable>
  </section>
  <div class="detail">
    {#if selectedID}
      {@render detail()}
    {:else}
      <PageHeader title={list.title} titleInPage />
      {#if rows.value?.length}<Message icon={list.icon} title={list.prompt} />{/if}
    {/if}
  </div>
</div>

<style>
  .columns {
    display: grid;
    grid-template-columns: 280px minmax(0, 1fr);
    margin-bottom: calc(-1 * var(--player-clearance));
    margin-left: calc(-1 * var(--gutter));
  }

  .list {
    --index-left: calc(var(--sidebar-width) + 248px);
    position: sticky;
    top: 0;
    height: 100dvh;
    padding: 0 10px var(--player-clearance);
    overflow: hidden auto;
    overscroll-behavior: contain;
    border-right: 1px solid var(--line);
    scrollbar-width: thin;
  }

  .list :global(.collection.indexed) { margin-right: 22px; }

  header {
    position: sticky;
    z-index: 2;
    top: 0;
    display: flex;
    align-items: center;
    height: var(--header-height);
    margin-inline: -10px;
    padding-inline: 18px 10px;
    background: var(--background);
  }

  .group-title { margin: 12px 8px 4px; font-size: var(--text-body); }
  .filter { margin-block: 0 8px; }
  .filter > :global(.field) { height: 36px; }

  .title {
    flex: 1;
    font-size: var(--text-title);
    font-weight: 700;
    letter-spacing: -0.015em;
  }

  .detail {
    min-width: 0;
    padding: 0 0 var(--player-clearance) var(--gutter);
  }

  .row {
    display: flex;
    gap: 10px;
    align-items: center;
    height: 100%;
    padding: 0 8px;
    border-radius: 8px;
  }

  .row:hover {
    background: var(--fill);
  }

  .row.selected {
    background: color-mix(in srgb, var(--accent) 16%, transparent);
    font-weight: 600;
  }

  .row:focus-visible {
    outline-offset: -2px;
  }

  .cover {
    --artwork-radius: 6px;
    flex: none;
    width: 40px;
  }

  .text {
    display: grid;
    flex: 1;
    min-width: 0;
  }

  .subtitle {
    color: var(--dim);
    font-size: var(--text-small);
    font-weight: 400;
  }

  .row > :global(.shared) {
    color: var(--dim);
  }
</style>
