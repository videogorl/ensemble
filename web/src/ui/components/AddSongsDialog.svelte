<script lang="ts">
  import Check from 'lucide-svelte/icons/check'
  import Plus from 'lucide-svelte/icons/plus'
  import { SvelteSet } from 'svelte/reactivity'
  import type { PlaylistRow, TrackRow } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import Artwork from './Artwork.svelte'
  import Dialog from './Dialog.svelte'
  import SearchField from './SearchField.svelte'

  let { playlist, onclose }: { playlist: PlaylistRow; onclose: () => void } = $props()
  const shown = 40
  const app = useApp()
  const added = new SvelteSet<string>()
  let text = $state('')
  let status = $state('')
  const results = app.load((library) => (text ? library.search(text) : Promise.resolve(undefined)))
  const tracks = $derived((results.value?.tracks ?? []).slice(0, shown))

  async function add(track: TrackRow) {
    added.add(track.id)
    try {
      if (playlist.kind === 'shared') await app.services.cloud.addToSharedPlaylist(playlist.id, [track.id])
      else {
        const copy = playlist.plexCopies?.length === 1 ? playlist.plexCopies[0] : undefined
        if (!copy) {
          const destinations = await app.services.library.playlistDestinations([track.id])
          const matching = playlist.plexCopies?.find(copy => copy.canEdit && copy.serverKey === destinations[0]?.key)
          if (!matching) throw new Error('This playlist has no editable copy on the song’s Plex server.')
          await app.services.library.editPlaylist(matching.id, { kind: 'add', trackIDs: [track.id] })
        } else await app.services.library.editPlaylist(copy.id, { kind: 'add', trackIDs: [track.id] })
      }
      status = `Added “${track.title}”`
    } catch (error) {
      added.delete(track.id)
      status = error instanceof Error ? error.message : `Couldn’t add “${track.title}”. Try again.`
    }
  }
</script>

<Dialog title="Add songs to “{playlist.title}”" {onclose}>
  <SearchField label="Find songs to add" value={text} onsearch={(value) => (text = value)} />
  <p class="status dim" role="status">{status}</p>
  <ul>
    {#each tracks as track (track.id)}
      <li>
        <span class="cover"><Artwork artwork={track.artwork} size={40} /></span>
        <span class="text">
          <span class="truncate">{track.title}</span>
          <span class="dim truncate">{track.artist ?? ''}</span>
        </span>
        <button
          class="icon-button"
          aria-label={added.has(track.id) ? `Added ${track.title}` : `Add ${track.title}`}
          disabled={added.has(track.id)}
          onclick={() => add(track)}
        >
          {#if added.has(track.id)}<Check size={18} />{:else}<Plus size={18} />{/if}
        </button>
      </li>
    {:else}
      <li class="hint dim">
        {#if results.failed}Search didn’t work. Try again.
        {:else if text && results.loaded && results.value}No songs match “{text}”.
        {:else if !text}Type a song or artist.{/if}
      </li>
    {/each}
  </ul>
</Dialog>

<style>
  .status {
    min-height: 1.35em;
    margin: 6px 0;
    font-size: var(--text-small);
  }

  ul {
    height: 340px;
    margin-right: -10px;
    padding-right: 10px;
    overflow: auto;
  }

  li {
    display: flex;
    gap: 12px;
    align-items: center;
    height: 54px;
  }

  .hint {
    justify-content: center;
  }

  .cover {
    --artwork-radius: 5px;
    width: 40px;
  }

  .text {
    display: grid;
    flex: 1;
    min-width: 0;
  }
</style>
