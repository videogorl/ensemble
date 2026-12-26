<script lang="ts">
  import Disc from 'lucide-svelte/icons/disc-3'
  import type { AlbumPage, TrackRow } from '../../lib/contract'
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
  import { count, runningTime, totalSeconds } from '../state/format'
  import { paths } from '../state/paths'

  let { id }: { id: string } = $props()
  const app = useApp()
  const page = app.load((library) => library.album(id))
  const details = app.load((library) => library.albumDetails(id))
  const releaseName = { album: 'Album', ep: 'EP', single: 'Single' }
  const releaseDate = new Intl.DateTimeFormat(undefined, { dateStyle: 'long', timeZone: 'UTC' })

  function formattedRelease(value?: string) {
    const date = value && /^\d{4}-\d{2}-\d{2}$/.test(value) ? Date.parse(value) : NaN
    return Number.isFinite(date) ? releaseDate.format(date) : undefined
  }

  function discs(tracks: TrackRow[]) {
    const groups = Map.groupBy(tracks, (track) => track.discNumber)
    return [...groups].map(([number, rows]) => ({ number, rows, start: tracks.indexOf(rows[0]) }))
  }

  const describe = ({ album, tracks }: AlbumPage) =>
    [
      album.year,
      album.genres[0],
      album.releaseFormat && album.releaseFormat !== 'album' ? releaseName[album.releaseFormat] : undefined,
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
            onradio={() => app.shuffle(tracks, { autoplay: true })}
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
          queue={{ tracks, offset: disc.start }}
        />
      {/each}
      {#if details.value}
        {const info = $derived(details.value)}
        {#if info.summary || info.genres.length || info.styles.length || info.label || info.released || album.year}
          <section class="album-about">
            <h2 class="section-title">About {album.title}</h2>
            <MediaFacts fields={[
              ['Genre', info.genres.join(', ')],
              ['Style', info.styles.join(', ')],
              ['Label', info.label],
              ['Released', formattedRelease(info.released) ?? album.year],
            ]} />
            {#if info.summary}<Biography text={info.summary} />{/if}
          </section>
        {/if}
        {#if info.moreBy.length}
          <Shelf title={`More by ${album.artist ?? 'Artist'}`} items={info.moreBy} key={(row) => row.id}>
            {#snippet card(row)}<ShelfCard item={{ kind: 'album', row }} />{/snippet}
          </Shelf>
        {/if}
        {#if info.related.length}
          <Shelf title="Related Albums" items={info.related} key={(row) => row.id}>
            {#snippet card(row)}<ShelfCard item={{ kind: 'album', row }} />{/snippet}
          </Shelf>
        {/if}
      {/if}
    {/if}
  {/snippet}
  {#snippet empty()}
    <Message icon={Disc} title="This album isn’t here" detail="It may have been removed from your library.">
      <a class="pill" href={paths.albums}>All Albums</a>
    </Message>
  {/snippet}
</Loadable>

<style>
  .album-about {
    display: grid;
    gap: 12px;
    padding-block-end: 16px;
  }

  .album-about h2 { margin-block-end: 0; }

  a:hover {
    text-decoration: underline;
    text-underline-offset: 3px;
  }
</style>
