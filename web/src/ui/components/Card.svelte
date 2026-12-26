<script lang="ts">
  import Ellipsis from 'lucide-svelte/icons/ellipsis'
  import Play from 'lucide-svelte/icons/play'
  import Users from 'lucide-svelte/icons/users'
  import type { ArtworkRef } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import type { MenuGroup } from '../state/overlays.svelte'
  import Artwork from './Artwork.svelte'

  interface Props {
    href?: string
    title: string
    subtitle?: string
    subtitleHref?: string
    artwork?: ArtworkRef
    round?: boolean
    shared?: boolean
    tabindex: 0 | -1
    menu: () => MenuGroup[]
    onplay: () => void
  }

  let { href, title, subtitle, subtitleHref, artwork, round = false, shared = false, tabindex, menu, onplay }: Props =
    $props()
  const app = useApp()
  const openMenu = (event: MouseEvent) => app.overlays.openMenu(event, title, menu())
</script>

<div class={['card', { round }]} role="group" aria-label={title} oncontextmenu={openMenu}>
  <div class="cover">
    {#if href}
      <a {href} {tabindex} data-primary aria-label={subtitle ? `${title}, ${subtitle}` : title}>
        <Artwork {artwork} {round} size={200} />
      </a>
      <button class="overlay play" {tabindex} aria-label="Play {title}" onclick={onplay}>
        <Play size={16} fill="currentColor" />
      </button>
    {:else}
      <button class="art-button" {tabindex} data-primary aria-label="Play {title}" onclick={onplay}>
        <Artwork {artwork} {round} size={200} />
      </button>
    {/if}
    <button class="overlay more" {tabindex} aria-label="More for {title}" aria-haspopup="menu" onclick={openMenu}>
      <Ellipsis size={18} />
    </button>
  </div>
  {#if href}
    <a class="title two-lines" {href} tabindex="-1" aria-hidden="true">{title}</a>
  {:else}
    <span class="title two-lines">{title}</span>
  {/if}
  <span class="subtitle dim">
    {#if shared}<Users size={13} />{/if}
    {#if subtitleHref}
      <a class="truncate" href={subtitleHref} {tabindex}>{subtitle}</a>
    {:else}
      <span class="truncate">{subtitle ?? ''}</span>
    {/if}
  </span>
</div>

<style>
  .cover {
    position: relative;
    --artwork-radius: 12px;
  }

  .cover > a,
  .art-button {
    display: block;
    width: 100%;
    border-radius: 12px;
  }

  .round .cover > a {
    border-radius: 50%;
  }

  .title {
    margin-top: 8px;
    font-weight: 600;
  }

  .round .title,
  .round .subtitle {
    justify-content: center;
    text-align: center;
  }

  .subtitle {
    display: flex;
    gap: 5px;
    align-items: center;
  }

  .overlay {
    position: absolute;
    bottom: 8px;
    display: grid;
    place-items: center;
    width: 34px;
    height: 34px;
    border-radius: 50%;
    background: var(--glass);
    box-shadow: var(--shadow-resting);
    color: var(--ink);
    opacity: 0;
    transition: opacity 0.15s;
  }

  .play {
    left: 8px;
  }

  .more {
    right: 8px;
  }

  .round .overlay {
    bottom: 2px;
  }

  .card:focus-within .overlay {
    opacity: 1;
  }

  @media (hover: hover) {
    .card:hover .overlay {
      opacity: 1;
    }

    .overlay:hover {
      background: var(--accent-fill);
      color: var(--on-accent);
    }

    .title:hover,
    .subtitle a:hover {
      text-decoration: underline;
      text-underline-offset: 2px;
    }
  }

  @media (hover: none) {
    .more {
      opacity: 1;
    }

    .more::after {
      content: '';
      position: absolute;
      inset: -5px;
    }

    .play {
      display: none;
    }
  }
</style>
