<script lang="ts">
  import ListMusic from 'lucide-svelte/icons/list-music'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import OpenSharedLink from '../components/OpenSharedLink.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import PlaylistGrid from '../components/PlaylistGrid.svelte'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
</script>

<PageHeader title="Playlists">
  {#snippet actions()}
    {#if app.cloud.phase === 'signedIn' || app.library.sources.some(source => source.enabled)}
      <button class="pill" onclick={() => (app.overlays.playlistEditor = { kind: 'create', trackIDs: [] })}>New Playlist…</button>
    {/if}
    <OpenSharedLink />
  {/snippet}
</PageHeader>
<Loadable resource={app.playlists} shape="grid" isEmpty={(rows) => rows.length === 0}>
  {#snippet children(rows)}
    {const shared = $derived(rows.filter((playlist) => playlist.kind === 'shared'))}
    {const own = $derived(rows.filter((playlist) => playlist.kind !== 'shared'))}
    {#if shared.length}
      <h2 class="section-title first">Shared Playlists</h2>
      <PlaylistGrid playlists={shared} />
      {#if own.length}<h2 class="section-title">Your Playlists</h2>{/if}
    {/if}
    {#if own.length}<PlaylistGrid playlists={own} />{/if}
  {/snippet}
  {#snippet empty()}
    <Message icon={ListMusic} title="No playlists yet" detail="Playlists you make in Plex or share with someone show up here." />
  {/snippet}
</Loadable>
