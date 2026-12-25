<script lang="ts">
  import Disc from 'lucide-svelte/icons/disc-3'
  import type { AlbumPage, TrackRow } from '../../lib/contract'
  import Hero from '../components/Hero.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import PlayActions from '../components/PlayActions.svelte'
  import TrackList from '../components/TrackList.svelte'
  import { useApp } from '../state/app.svelte'
  import { count, runningTime, totalSeconds } from '../state/format'
  import { paths } from '../state/paths'

  let { id }: { id: string } = $props()
  const app = useApp()
  const page = app.load((library) => library.album(id))

  function discs(tracks: TrackRow[]) {
    const groups = Map.groupBy(tracks, (track) => track.discNumber)
    return [...groups].map(([number, rows]) => ({ number, rows, start: tracks.indexOf(rows[0]) }))
  }

  const describe = ({ album, tracks }: AlbumPage) =>
    [
      album.year,
      album.genres[0],
      count(tracks.length, 'song'),
      runningTime(totalSeconds(tracks)),
    ]
      .filter(Boolean)
      .join(' · ')
</script>

<PageHeader title={page.value?.album.title ?? ''} titleInPage backTo={paths.albums} />
<Loadable resource={page} shape="detail" isEmpty={(value) => !value}>
  {#snippet children(value)}
    {#if value}
      {const { album, tracks } = $derived(value)}
      <Hero title={album.title} artwork={album.artwork} details={describe(value)}>
        {#snippet byline()}
          {#if album.artistID}<a href={paths.artist(album.artistID)}>{album.artist}</a>{:else}{album.artist ?? ''}{/if}
        {/snippet}
        {#snippet actions()}
          <PlayActions
            title={album.title}
            disabled={!tracks.length}
            menu={() => app.albumMenu(album)}
            onplay={() => app.play(tracks)}
            onshuffle={() => app.shuffle(tracks)}
          />
        {/snippet}
      </Hero>
      {const groups = $derived(discs(tracks))}
      {#each groups as disc (disc.number)}
        {#if groups.length > 1}<h2 class="section-title">Disc {disc.number}</h2>{/if}
        <TrackList
          tracks={disc.rows}
          label={groups.length > 1 ? `Disc ${disc.number}` : 'Songs'}
          lead="number"
          layout="artist"
          familiarArtist={album.artist}
          onplay={(index) => app.play(tracks, disc.start + index)}
        />
      {/each}
    {/if}
  {/snippet}
  {#snippet empty()}
    <Message icon={Disc} title="This album isn’t here" detail="It may have been removed from your library.">
      <a class="pill" href={paths.albums}>All Albums</a>
    </Message>
  {/snippet}
</Loadable>

<style>
  a:hover {
    text-decoration: underline;
    text-underline-offset: 3px;
  }
</style>
