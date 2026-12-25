<script lang="ts">
  import ListMusic from 'lucide-svelte/icons/list-music'
  import Plus from 'lucide-svelte/icons/plus'
  import Users from 'lucide-svelte/icons/users'
  import type { PlaylistRow } from '../../lib/contract'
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

  const isEditable = (playlist: PlaylistRow) => playlist.kind === 'shared' && playlist.canEdit
  const describe = ({ trackCount, durationSeconds, kind }: PlaylistRow) =>
    [
      kind === 'smart' && 'Smart playlist',
      count(trackCount, 'song'),
      durationSeconds && runningTime(durationSeconds),
    ]
      .filter(Boolean)
      .join(' · ')

  async function remove(playlist: PlaylistRow, entryID: string) {
    const removed = await app.attempt(
      app.services.cloud.removeFromSharedPlaylist(playlist.id, [entryID]),
      'Couldn’t remove that song. Try again.',
    )
    if (removed) app.overlays.show(`Removed from “${playlist.title}”`)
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
            {#if isEditable(playlist)}
              <button class="pill" onclick={() => (addingSongs = true)}><Plus size={16} /><span class="add-label">Add Songs</span></button>
            {/if}
          </PlayActions>
        {/snippet}
      </Hero>
      {#if tracks.length}
        <TrackList
          {tracks}
          entryIDs={entries.map((entry) => entry.entryID)}
          playlist={isEditable(playlist)
            ? { title: playlist.title, remove: (entryID) => void remove(playlist, entryID) }
            : undefined}
        />
      {:else}
        <Message
          icon={ListMusic}
          title="No songs yet"
          detail={isEditable(playlist) ? 'Add the first one and it shows up for both of you.' : undefined}
        >
          {#if isEditable(playlist)}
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
