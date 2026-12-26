<script lang="ts">
  import type { PlaylistRow } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import Artwork from './Artwork.svelte'
  import Dialog from './Dialog.svelte'

  const app = useApp()
  const request = $derived(app.overlays.addingToPlaylist)
  const close = () => (app.overlays.addingToPlaylist = undefined)
  const selection = app.load(async library => {
    const current = request
    if (!current) return
    const tracks = await current.trackIDs()
    return { tracks, destinations: await library.playlistDestinations(tracks) }
  })
  let selected = $state('')
  let saving = $state(false)
  const serverKey = $derived(selected || selection.value?.destinations[0]?.key)

  function serverFor(playlist: PlaylistRow) {
    const copies = playlist.plexCopies ?? []
    return copies.length === 1 ? copies[0].serverKey : serverKey
  }

  function compatibleCount(playlist: PlaylistRow) {
    if (playlist.kind === 'shared') return selection.value?.tracks.length ?? 0
    return selection.value?.destinations.find(server => server.key === serverFor(playlist))?.trackIDs.length ?? 0
  }

  function startCreate(title?: string) {
    const tracks = selection.value?.tracks
    if (!tracks?.length) return
    app.overlays.playlistEditor = {
      kind: 'create', trackIDs: tracks, title, serverKey, acrossSources: request?.queue,
    }
    close()
  }

  async function choose(playlist: PlaylistRow) {
    const tracks = selection.value?.tracks
    if (!tracks?.length || saving || !compatibleCount(playlist)) return
    if (playlist.kind === 'plex' && (playlist.plexCopies?.length ?? 0) > 1
      && !playlist.plexCopies?.some(copy => copy.canEdit && copy.serverKey === serverKey)) {
      startCreate(playlist.title)
      return
    }
    saving = true
    try {
      const target = (playlist.plexCopies?.length ?? 0) > 1 ? serverKey : undefined
      if (await app.addToPlaylist(playlist, tracks, target)) close()
    } finally {
      saving = false
    }
  }
</script>

{#if request}
  <Dialog title={request.queue ? request.title : `Add “${request.title}” to Playlist`} onclose={close}>
    {#if (selection.value?.destinations.length ?? 0) > 1 && !request.queue}
        <label>Plex server
          <select value={serverKey} onchange={(event) => (selected = event.currentTarget.value)}>
            {#each selection.value?.destinations ?? [] as server (server.key)}
              <option value={server.key}>{server.label} · {count(server.trackIDs.length, 'song')}</option>
            {/each}
          </select>
        </label>
    {/if}
    {#if selection.value?.tracks.length && (selection.value.destinations.length || app.cloud.phase === 'signedIn')}
      <button class="pill new" disabled={saving} onclick={() => startCreate()}>New Playlist…</button>
    {/if}
    {#if selection.failed}<p role="alert">Couldn’t get those songs. Try again.</p>{/if}
    <ul>
      {#each ['plex', 'shared'] as kind (kind)}
        {const rows = $derived(app.editablePlaylists.filter(playlist => playlist.kind === kind))}
        {#if rows.length}<li><h3>{kind === 'plex' ? 'Plex Playlists' : 'Shared Playlists'}</h3></li>{/if}
        {#each rows as playlist (playlist.id)}
        <li>
          <button disabled={saving || !compatibleCount(playlist)} onclick={() => choose(playlist)}>
            <span class="cover"><Artwork artwork={playlist.artwork} size={44} /></span>
            <span class="text">
              <span class="truncate">{playlist.title}</span>
              <span class="dim truncate">
                {#if playlist.kind === 'plex' && selection.value}
                  {compatibleCount(playlist)} of {count(selection.value.tracks.length, 'song')} can be added
                {:else}
                  {count(playlist.trackCount, 'song')}{playlist.otherOwnerName ? ` · with ${playlist.otherOwnerName}` : ''}
                {/if}
              </span>
            </span>
          </button>
        </li>
        {/each}
      {/each}
    </ul>
  </Dialog>
{/if}

<style>
  label { display: grid; gap: 4px; margin-bottom: 8px; }
  select { padding: 7px 9px; background: var(--fill); color: var(--ink); border-radius: 8px; }
  .new { width: fit-content; margin-bottom: 8px; }
  h3 { padding: 6px 8px; color: var(--dim); font-size: var(--text-caption); }
  ul {
    margin-inline: -8px;
    overflow: auto;
  }

  li button {
    display: flex;
    gap: 12px;
    align-items: center;
    width: 100%;
    padding: 8px;
    border-radius: 10px;
  }

  button:focus-visible {
    outline-offset: -2px;
  }

  button:hover {
    background: var(--fill);
  }

  .cover {
    --artwork-radius: 6px;
    width: 44px;
  }

  .text {
    display: grid;
    min-width: 0;
  }
</style>
