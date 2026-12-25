<script lang="ts">
  import type { PlaylistRow } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import Artwork from './Artwork.svelte'
  import Dialog from './Dialog.svelte'

  const app = useApp()
  const request = $derived(app.overlays.addingToPlaylist)
  const close = () => (app.overlays.addingToPlaylist = undefined)

  async function choose(playlist: PlaylistRow) {
    const trackIDs = request?.trackIDs
    close()
    if (!trackIDs) return
    try {
      await app.addToPlaylist(playlist, await trackIDs())
    } catch {
      app.overlays.show('Couldn’t get those songs. Try again.')
    }
  }
</script>

{#if request}
  <Dialog title="Add “{request.title}” to" onclose={close}>
    <ul>
      {#each app.editablePlaylists as playlist (playlist.id)}
        <li>
          <button onclick={() => choose(playlist)}>
            <span class="cover"><Artwork artwork={playlist.artwork} size={44} /></span>
            <span class="text">
              <span class="truncate">{playlist.title}</span>
              <span class="dim truncate">
                {count(playlist.trackCount, 'song')}{playlist.otherOwnerName ? ` · with ${playlist.otherOwnerName}` : ''}
              </span>
            </span>
          </button>
        </li>
      {/each}
    </ul>
  </Dialog>
{/if}

<style>
  ul {
    margin-inline: -8px;
    overflow: auto;
  }

  button {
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
