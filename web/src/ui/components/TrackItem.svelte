<script module lang="ts">
  export type TrackLayout = 'artist-album' | 'artist' | 'stacked'
</script>

<script lang="ts">
  import Ellipsis from 'lucide-svelte/icons/ellipsis'
  import Heart from 'lucide-svelte/icons/heart'
  import HeartOff from 'lucide-svelte/icons/heart-off'
  import Play from 'lucide-svelte/icons/play'
  import Volume2 from 'lucide-svelte/icons/volume-2'
  import type { Snippet } from 'svelte'
  import type { TrackRow } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { clock } from '../state/format'
  import type { MenuGroup } from '../state/overlays.svelte'
  import { paths } from '../state/paths'
  import Artwork from './Artwork.svelte'

  interface Props {
    track: TrackRow
    tabindex: 0 | -1
    lead: 'number' | 'artwork'
    layout?: TrackLayout
    familiarArtist?: string
    playing?: boolean
    menu: () => MenuGroup[]
    onplay: () => void
    accessory?: Snippet
  }

  let { track, tabindex, lead, layout = 'artist-album', familiarArtist, playing, menu, onplay, accessory }: Props = $props()
  const app = useApp()
  const artist = $derived(track.artist === familiarArtist ? undefined : track.artist)
  const isPlaying = $derived(playing ?? app.currentTrack?.id === track.id)
  const rating = $derived(app.rating(track))
  const favorite = $derived(rating === 'favorite')
  const openMenu = (event: MouseEvent) => app.overlays.openMenu(event, track.title, menu())
  const label = $derived(
    [track.title, track.artist, clock(track.durationSeconds), rating === 'disliked' ? 'Disliked' : undefined, track.unplayableReason].filter(Boolean).join(', '),
  )
</script>

<div
  class={[`track ${layout}`, { playing: isPlaying, unplayable: track.unplayableReason }]}
  role="group"
  aria-label={track.title}
  oncontextmenu={openMenu}
>
  <span class="lead {lead}" aria-hidden="true">
    {#if lead === 'artwork'}<Artwork artwork={track.artwork} size={44} />{/if}
    <span class="resting">
      {#if isPlaying}<Volume2 size={16} />{:else if lead === 'number'}{track.trackNumber}{/if}
    </span>
    {#if !track.unplayableReason}<span class="hovering"><Play size={14} fill="currentColor" /></span>{/if}
  </span>

  <button
    class="main"
    data-primary
    {tabindex}
    aria-label={label}
    aria-current={isPlaying || undefined}
    aria-disabled={track.unplayableReason ? true : undefined}
    onclick={onplay}
  >
    <span class={['title', layout === 'stacked' ? 'truncate' : 'two-lines']}>{track.title}</span>
    {#if track.unplayableReason}
      <span class="detail truncate always">{track.unplayableReason}</span>
    {:else if artist}
      <span class="detail truncate">{artist}</span>
    {/if}
  </button>

  {#if layout === 'artist-album' || (layout === 'artist' && artist)}
    <span class="column truncate">
      {#if artist && track.artistID}
        <a href={paths.artist(track.artistID)} {tabindex}>{artist}</a>
      {:else}{artist}{/if}
    </span>
  {/if}
  {#if layout === 'artist-album'}
    <span class="column truncate">
      {#if track.albumID}
        <a href={paths.album(track.albumID)} {tabindex}>{track.album}</a>
      {:else}{track.album ?? ''}{/if}
    </span>
  {/if}

  <button
    class={['heart icon-button', { favorite }]}
    {tabindex}
    aria-pressed={favorite}
    aria-label="Favorite {track.title}"
    onclick={() => app.toggleFavorite(track)}
  >
    {#if rating === 'disliked'}<HeartOff size={15} />{:else}<Heart size={15} fill={favorite ? 'currentColor' : 'none'} />{/if}
  </button>
  <span class="time">{clock(track.durationSeconds)}</span>
  <button class="icon-button" {tabindex} aria-label="More for {track.title}" aria-haspopup="menu" onclick={openMenu}>
    <Ellipsis size={17} />
  </button>
  {@render accessory?.()}
</div>

<style>
  .track {
    position: relative;
    display: flex;
    gap: 12px;
    align-items: center;
    height: 100%;
    padding: 0 4px 0 10px;
    border-radius: 8px;
    font-variant-numeric: tabular-nums;
  }

  .track::before {
    content: '';
    position: absolute;
    inset: 0 4px auto 10px;
    border-top: 1px solid var(--line);
  }

  .lead {
    position: relative;
    display: grid;
    flex: none;
    place-items: center;
    color: var(--dim);
  }

  .lead > :global(*) {
    grid-area: 1 / 1;
  }

  .lead.number {
    width: 28px;
  }

  .lead.artwork {
    --artwork-radius: 5px;
    width: 36px;
  }

  .hovering {
    display: none;
  }

  .artwork .resting:not(:empty),
  .artwork .hovering {
    z-index: 1;
    place-items: center;
    width: 36px;
    height: 36px;
    border-radius: 5px;
    background: #000000a6;
    color: #fff;
  }

  .artwork .resting:not(:empty) {
    display: grid;
  }

  .main {
    display: flex;
    flex: 1.5;
    flex-direction: column;
    justify-content: center;
    min-width: 0;
    height: 100%;
  }

  .main::after {
    content: '';
    position: absolute;
    inset: 0;
    border-radius: 8px;
  }

  .title.two-lines {
    line-height: 1.2;
  }

  .main:focus-visible {
    outline: none;
  }

  .main:focus-visible::after {
    outline: 2px solid var(--focus-ring, var(--accent-text));
    outline-offset: -2px;
  }

  .detail,
  .column,
  .time {
    color: var(--dim);
  }

  .detail {
    font-size: var(--text-small);
  }

  .column {
    display: none;
    flex: 1;
    min-width: 0;
  }

  .column a,
  .icon-button {
    position: relative;
    z-index: 1;
  }

  .time {
    min-width: 36px;
    text-align: right;
  }

  .heart {
    color: var(--dim);
  }

  .heart:not(.favorite) {
    opacity: 0;
  }

  .heart.favorite {
    color: var(--accent-text);
  }

  .track:focus-within .heart {
    opacity: 1;
  }

  .playing .title {
    color: var(--accent-text);
    font-weight: 600;
  }

  .playing .number {
    color: var(--accent-text);
  }

  .unplayable .title {
    color: var(--dim);
  }

  .unplayable .lead :global(.artwork) {
    opacity: 0.45;
  }

  @media (hover: hover) {
    .track:hover {
      background: var(--fill);
    }

    .track:hover .heart {
      opacity: 1;
    }

    .track:not(.unplayable):hover .hovering {
      display: grid;
    }

    .track:not(.unplayable):hover .number .resting {
      visibility: hidden;
    }

    .column a:hover {
      text-decoration: underline;
      text-underline-offset: 2px;
    }
  }

  @container (max-width: 599px) {
    .track {
      gap: 10px;
      padding: 0;
    }

    .track::before {
      inset-inline: 0;
    }

    .heart:not(.favorite) {
      display: none;
    }

    .heart {
      width: 20px;
    }

    .stacked .time {
      display: none;
    }
  }

  @container (min-width: 720px) {
    .title {
      -webkit-line-clamp: 1;
      line-clamp: 1;
    }

    .column {
      display: block;
    }

    .track:not(.stacked) .detail:not(.always) {
      display: none;
    }
  }
</style>
