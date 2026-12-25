<script lang="ts">
  import MicVocal from 'lucide-svelte/icons/mic-vocal'
  import AlbumGrid from '../components/AlbumGrid.svelte'
  import Biography from '../components/Biography.svelte'
  import Hero from '../components/Hero.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import PlayActions from '../components/PlayActions.svelte'
  import TrackList from '../components/TrackList.svelte'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import { paths } from '../state/paths'

  let { id }: { id: string } = $props()
  const app = useApp()
  const page = app.load((library) => library.artist(id))
  const everything = () => app.artistTracks(id)
</script>

<PageHeader title={page.value?.artist.name ?? ''} titleInPage backTo={paths.artists} />
<Loadable resource={page} shape="detail" isEmpty={(value) => !value}>
  {#snippet children(value)}
    {#if value}
      {const { artist, biography, albums, popular } = $derived(value)}
      <Hero title={artist.name} artwork={artist.artwork} round details={count(albums.length, 'album')}>
        {#snippet actions()}
          <PlayActions
            title={artist.name}
            disabled={!albums.length}
            menu={() => app.artistMenu(artist)}
            onplay={() => app.playFrom(everything)}
            onshuffle={() => app.shuffleFrom(everything)}
          />
        {/snippet}
      </Hero>
      {#if biography}<Biography text={biography} />{/if}
      {#if popular.length}
        <h2 class="section-title">Popular</h2>
        <TrackList tracks={popular} label="Popular songs" />
      {/if}
      {#if albums.length}
        <h2 class="section-title">Albums</h2>
        <AlbumGrid {albums} subtitle="year" />
      {/if}
    {/if}
  {/snippet}
  {#snippet empty()}
    <Message icon={MicVocal} title="This artist isn’t here" detail="They may have been removed from your library.">
      <a class="pill" href={paths.artists}>All Artists</a>
    </Message>
  {/snippet}
</Loadable>
