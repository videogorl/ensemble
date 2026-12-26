<script lang="ts">
  import MicVocal from 'lucide-svelte/icons/mic-vocal'
  import AlbumGrid from '../components/AlbumGrid.svelte'
  import Biography from '../components/Biography.svelte'
  import MediaFacts from '../components/MediaFacts.svelte'
  import Shelf from '../components/Shelf.svelte'
  import ShelfCard from '../components/ShelfCard.svelte'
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
  const details = app.load((library) => library.artistDetails(id))
  const releases = $derived(Map.groupBy(page.value?.albums ?? [], (album) =>
    album.releaseFormat === 'single' || album.releaseFormat === 'ep' ? 'single' : 'album'))
  const studio = $derived(releases.get('album') ?? [])
  const singles = $derived(releases.get('single') ?? [])
  const counts = $derived.by(() => {
    const eps = singles.filter(album => album.releaseFormat === 'ep').length
    return ([[studio.length, 'album'], [singles.length - eps, 'single'], [eps, 'EP']] as const)
      .filter(([total]) => total).map(([total, noun]) => count(total, noun)).join(' · ')
  })
  const everything = () => app.artistTracks(id)
</script>

<PageHeader title={page.value?.artist.name ?? ''} titleInPage backTo={paths.artists} />
<Loadable resource={page} shape="detail" isEmpty={(value) => !value}>
  {#snippet children(value)}
    {#if value}
      {const { artist, albums, favorites, popular } = $derived(value)}
      <Hero title={artist.name} artwork={artist.artwork} round details={counts}>
        {#snippet actions()}
          <PlayActions
            title={artist.name}
            disabled={!albums.length}
            menu={() => app.artistMenu(artist)}
            onplay={() => app.playFrom(everything)}
            onshuffle={() => app.shuffleFrom(everything)}
            onradio={() => app.radioFrom(everything)}
          />
        {/snippet}
      </Hero>
      {#if popular.length}
        <h2 class="section-title">Popular</h2>
        <TrackList tracks={popular} label="Popular songs" />
      {/if}
      {#if studio.length}
        <h2 class="section-title">Albums</h2>
        <AlbumGrid albums={studio} subtitle="year" />
      {/if}
      {#if singles.length}
        <h2 class="section-title">Singles &amp; EPs</h2>
        <AlbumGrid albums={singles} subtitle="year" />
      {/if}
      {#if favorites.length}
        <h2 class="section-title">Favorited Tracks</h2>
        <TrackList tracks={favorites} label="Favorited Tracks" />
      {/if}
      {#if details.value}
        {const info = $derived(details.value)}
        {#if info.biography || info.country || info.genres.length || info.styles.length}
          <section class="artist-about">
            <h2 class="section-title">About {artist.name}</h2>
            <MediaFacts fields={[
              ['Country', info.country],
              ['Genre', info.genres.join(', ')],
              ['Style', info.styles.join(', ')],
            ]} />
            {#if info.biography}<Biography text={info.biography} />{/if}
          </section>
        {/if}
        {#if info.related.length}
          <Shelf title="Related Artists" items={info.related} key={(row) => row.id}>
            {#snippet card(row)}<ShelfCard item={{ kind: 'artist', row }} />{/snippet}
          </Shelf>
        {/if}
      {/if}
    {/if}
  {/snippet}
  {#snippet empty()}
    <Message icon={MicVocal} title="This artist isn’t here" detail="They may have been removed from your library.">
      <a class="pill" href={paths.artists}>All Artists</a>
    </Message>
  {/snippet}
</Loadable>

<style>
  .artist-about {
    display: grid;
    gap: 12px;
    padding-block-end: 16px;
  }

  .artist-about h2 { margin-block-end: 0; }
</style>
