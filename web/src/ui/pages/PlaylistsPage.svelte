<script lang="ts">
  import ListMusic from 'lucide-svelte/icons/list-music'
  import Plus from 'lucide-svelte/icons/plus'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import OpenSharedLink from '../components/OpenSharedLink.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import SearchField from '../components/SearchField.svelte'
  import SortButton from '../components/SortButton.svelte'
  import { playlistGrouping, playlistList, playlistSections } from '../state/playlistList'
  import PlaylistGrid from '../components/PlaylistGrid.svelte'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  const view = playlistList(app.router)
</script>

<PageHeader title="Playlists">
  {#snippet actions()}
    {#if app.canCreatePlaylist}
      <button class="icon-button" aria-label="New Playlist" title="New Playlist" onclick={() => app.newPlaylist()}>
        <Plus size={18} />
      </button>
    {/if}
    <SortButton {view} grouping={playlistGrouping} />
    <OpenSharedLink />
  {/snippet}
</PageHeader>
<SearchField label="Filter playlists" value={view.text} onsearch={filter => view.choose({ filter })} />
<Loadable resource={app.playlists} shape="grid" isEmpty={(rows) => rows.length === 0}>
  {#snippet children(rows)}
    {const sections = $derived(playlistSections(rows, view))}
    {#if sections.some(section => section.rows.length)}
      {#each sections as section, index (section.id)}
        {#if section.title}<h2 class={['section-title', { first: index === 0 }]}>{section.title}</h2>{/if}
        <PlaylistGrid playlists={section.rows} />
      {/each}
    {:else}
      <Message icon={ListMusic} title="No matching playlists" />
    {/if}
  {/snippet}
  {#snippet empty()}
    <Message icon={ListMusic} title="No playlists yet" detail="Playlists you make in Plex or share with someone show up here." />
  {/snippet}
</Loadable>
