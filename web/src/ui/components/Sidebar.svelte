<script lang="ts">
  import ListMusic from 'lucide-svelte/icons/list-music'
  import Plus from 'lucide-svelte/icons/plus'
  import Search from 'lucide-svelte/icons/search'
  import Users from 'lucide-svelte/icons/users'
  import type { PlaylistRow } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import Artwork from './Artwork.svelte'
  import { isWithin, libraryDestinations } from './destinations'
  import PinRows from './PinRows.svelte'
  import SidebarSection from './SidebarSection.svelte'

  const app = useApp()
  const playlists = $derived((!app.signedOut && app.playlists.value) || [])
  const smart = $derived(playlists.filter(({ kind }) => kind === 'smart'))
  const regular = $derived(playlists.filter(({ kind }) => kind !== 'smart'))
  const playlistsSettled = $derived(app.signedOut || app.playlists.loaded || app.playlists.failed)
  const allPlaylistsSelected = $derived(
    isWithin(app.router.path, paths.playlists) && !playlists.some(({ id }) => app.router.path === paths.playlist(id)),
  )
  const selected = (href: string) => isWithin(app.router.path, href)
</script>

{#snippet playlistRow(playlist: PlaylistRow)}
  {const href = $derived(paths.playlist(playlist.id))}
  <a
    class={['item', { selected: app.router.path === href }]}
    aria-current={app.router.path === href ? 'page' : undefined}
    oncontextmenu={(event) => app.overlays.openMenu(event, playlist.title, app.playlistMenu(playlist))}
    {href}
  >
    <span class="cover"><Artwork artwork={playlist.artwork} size={22} /></span>
    <span class="truncate">{playlist.title}</span>
    {#if playlist.kind === 'shared'}<Users class="shared" size={14} aria-label="Shared" />{/if}
  </a>
{/snippet}

<nav aria-label="Library">
  <a class={['search', { selected: selected(paths.search) }]} href={paths.search} aria-keyshortcuts="/">
    <Search size={15} />Search
  </a>
  <h2>Library</h2>
  {#each libraryDestinations as { href, title, icon: Icon } (href)}
    <a class={['item', { selected: selected(href) }]} aria-current={selected(href) ? 'page' : undefined} {href}>
      <Icon size={17} stroke-width={1.9} /><span>{title}</span>
    </a>
  {/each}
  {#if !app.signedOut && app.cloud.pins.length && app.pins.value?.length}
    <SidebarSection title="Pins"><PinRows /></SidebarSection>
  {/if}
  {#if playlistsSettled}
    {#if smart.length}
      <SidebarSection title="Smart Playlists">
        {#each smart as playlist (playlist.id)}{@render playlistRow(playlist)}{/each}
      </SidebarSection>
    {/if}
    <SidebarSection title="Playlists">
      <a
        class={['item', { selected: allPlaylistsSelected }]}
        aria-current={allPlaylistsSelected ? 'page' : undefined}
        href={paths.playlists}
      >
        <ListMusic size={17} stroke-width={1.9} /><span>All Playlists</span>
      </a>
      {#if app.cloud.phase === 'signedIn' || app.library.sources.some(source => source.enabled)}
        <button class="item create" onclick={() => (app.overlays.playlistEditor = { kind: 'create', trackIDs: [] })}>
          <Plus size={17} /><span>New Playlist…</span>
        </button>
      {/if}
      {#each regular as playlist (playlist.id)}{@render playlistRow(playlist)}{/each}
    </SidebarSection>
  {/if}
</nav>

<style>
  nav {
    position: fixed;
    inset: 0 auto 0 0;
    width: var(--sidebar-width);
    padding: 14px 10px;
    overflow: auto;
    border-right: 1px solid var(--line);
    background: var(--sidebar);
    scrollbar-width: thin;
  }

  h2 {
    padding: 16px 9px 5px;
    color: var(--dim);
    font-size: var(--text-caption);
    font-weight: 600;
  }

  a, .create {
    display: flex;
    gap: 9px;
    align-items: center;
    min-height: 30px;
    padding: 0 9px;
    border-radius: 7px;
  }

  .search {
    height: 32px;
    background: var(--fill);
    color: var(--dim);
  }

  .item > :global(.lucide:first-child) {
    color: var(--accent-text);
  }

  .item > :global(.shared) {
    color: var(--dim);
  }

  .item > span:not(.cover) {
    flex: 1;
  }

  .cover {
    --artwork-radius: 4px;
    flex: none;
    width: 22px;
    margin: 0 -2px 0 -3px;
  }

  .create { width: 100%; text-align: left; }

  a:hover, .create:hover {
    background: var(--fill);
  }

  a.selected {
    background: color-mix(in srgb, var(--accent) 16%, transparent);
    color: var(--ink);
    font-weight: 600;
  }

  a:focus-visible {
    outline-offset: -2px;
  }

  @media (max-width: 767px) {
    nav {
      display: none;
    }
  }
</style>
