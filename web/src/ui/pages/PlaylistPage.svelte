<script lang="ts">
  import ArrowDown from 'lucide-svelte/icons/arrow-down'
  import ArrowUp from 'lucide-svelte/icons/arrow-up'
  import ListMusic from 'lucide-svelte/icons/list-music'
  import Plus from 'lucide-svelte/icons/plus'
  import Users from 'lucide-svelte/icons/users'
  import type { PlaylistEntry, PlaylistRow } from '../../lib/contract'
  import AddSongsDialog from '../components/AddSongsDialog.svelte'
  import Hero from '../components/Hero.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import PlayActions from '../components/PlayActions.svelte'
  import TrackList from '../components/TrackList.svelte'
  import { useApp } from '../state/app.svelte'
  import { count, runningTime } from '../state/format'
  import { paths } from '../state/paths'

  let { id }: { id: string } = $props()
  const app = useApp()
  const page = app.load((library) => library.playlist(id))
  let addingSongs = $state(false)

  const describe = ({ trackCount, durationSeconds, kind }: PlaylistRow) =>
    [
      kind === 'smart' && 'Smart playlist',
      count(trackCount, 'song'),
      durationSeconds && runningTime(durationSeconds),
    ]
      .filter(Boolean)
      .join(' · ')

  const failure = (error: unknown) => error instanceof Error ? error.message : 'Couldn’t update the playlist. Try again.'

  async function remove(playlist: PlaylistRow, entry: PlaylistEntry) {
    const edit = entry.plex
    const removed = await app.attempt(
      edit ? app.services.library.editPlaylist(edit.playlistID, { kind: 'remove', itemID: edit.itemID })
        : app.services.cloud.removeFromSharedPlaylist(playlist.id, [entry.entryID]),
      failure,
    )
    if (removed) app.overlays.show(`Removed from “${playlist.title}”`)
  }

  function moves(playlist: PlaylistRow, entries: PlaylistEntry[], entry: PlaylistEntry) {
    const edit = entry.plex
    if (!edit && playlist.kind !== 'shared') return []
    const own = edit ? entries.filter(candidate => candidate.plex?.playlistID === edit.playlistID) : entries
    const index = own.indexOf(entry)
    const move = async (after?: PlaylistEntry) => {
      const command = { kind: 'move' as const, itemID: edit?.itemID ?? entry.entryID, afterID: after?.plex?.itemID ?? after?.entryID ?? null }
      const saved = await app.attempt(edit ? app.services.library.editPlaylist(edit.playlistID, command)
        : app.services.cloud.editSharedPlaylist(playlist.id, command), failure)
      if (saved) app.overlays.announcement = `Moved ${entry.track.title} in the playlist.`
    }
    return [
      ...(index > 0 ? [{ label: 'Move Up', icon: ArrowUp, run: () => void move(own[index - 2]) }] : []),
      ...(index < own.length - 1 ? [{ label: 'Move Down', icon: ArrowDown, run: () => void move(own[index + 1]) }] : []),
    ]
  }
</script>

<PageHeader title={page.value?.playlist.title ?? ''} titleInPage backTo={paths.playlists} />
<Loadable resource={page} shape="detail" isEmpty={(value) => !value}>
  {#snippet children(value)}
    {#if value}
      {const { playlist, entries } = $derived(value)}
      {const tracks = $derived(entries.map((entry) => entry.track))}
      <Hero title={playlist.title} artwork={playlist.artwork} details={describe(playlist)}>
        {#snippet byline()}
          {#if playlist.kind === 'shared'}
            <Users size={17} />{playlist.otherOwnerName ? `Shared with ${playlist.otherOwnerName}` : 'Shared Playlist'}
          {/if}
        {/snippet}
        {#snippet actions()}
          <PlayActions
            title={playlist.title}
            disabled={!tracks.length}
            menu={() => app.playlistMenu(playlist)}
            onplay={() => app.play(tracks)}
            onshuffle={() => app.shuffle(tracks)}
          >
            {#if playlist.canEdit}
              <button class="pill" onclick={() => (addingSongs = true)}><Plus size={16} /><span class="add-label">Add Songs</span></button>
            {/if}
          </PlayActions>
        {/snippet}
      </Hero>
      {#if tracks.length}
        <TrackList
          {tracks}
          entryIDs={entries.map((entry) => entry.entryID)}
          playlist={playlist.canEdit
            ? {
              title: playlist.title,
              canRemove: entryID => playlist.kind === 'shared' || entries.some(entry => entry.entryID === entryID && entry.plex),
              remove: entryID => {
                const entry = entries.find(row => row.entryID === entryID)
                if (entry) void remove(playlist, entry)
              },
              moves: entryID => {
                const entry = entries.find(row => row.entryID === entryID)
                return entry ? moves(playlist, entries, entry) : []
              },
            }
            : undefined}
        />
      {:else}
        <Message
          icon={ListMusic}
          title="No songs yet"
          detail={playlist.canEdit && playlist.kind === 'shared' ? 'Add the first one and it shows up for both of you.' : undefined}
        >
          {#if playlist.canEdit}
            <button class="pill" onclick={() => (addingSongs = true)}><Plus size={16} />Add Songs</button>
          {/if}
        </Message>
      {/if}
      {#if addingSongs}<AddSongsDialog {playlist} onclose={() => (addingSongs = false)} />{/if}
    {/if}
  {/snippet}
  {#snippet empty()}
    <Message icon={ListMusic} title="This playlist isn’t here" detail="It may have been deleted or is no longer shared.">
      <a class="pill" href={paths.playlists}>All Playlists</a>
    </Message>
  {/snippet}
</Loadable>

<style>
  @media (max-width: 599px) {
    .add-label {
      position: absolute;
      clip-path: inset(50%);
    }
  }
</style>
