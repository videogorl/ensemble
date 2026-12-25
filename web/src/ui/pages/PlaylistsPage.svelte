<script lang="ts">
  import Link from 'lucide-svelte/icons/link'
  import ListMusic from 'lucide-svelte/icons/list-music'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import PlaylistGrid from '../components/PlaylistGrid.svelte'
  import ShareLinkDialog from '../components/ShareLinkDialog.svelte'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  let openingLink = $state(false)
</script>

<PageHeader title="Playlists">
  {#snippet actions()}
    {#if app.cloud.phase === 'signedIn'}
      <button class="icon-button" aria-label="Open a shared link" title="Open a shared link" onclick={() => (openingLink = true)}>
        <Link size={18} />
      </button>
    {/if}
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

{#if openingLink}<ShareLinkDialog onclose={() => (openingLink = false)} />{/if}

<style>
  .first {
    margin-top: 6px;
  }
</style>
