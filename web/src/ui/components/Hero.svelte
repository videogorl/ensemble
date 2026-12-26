<script lang="ts">
  import type { Snippet } from 'svelte'
  import type { ArtworkRef } from '../../lib/contract'
  import Artwork from './Artwork.svelte'

  interface Props {
    title: string
    artwork?: ArtworkRef
    round?: boolean
    byline?: Snippet
    details: string
    actions: Snippet
  }

  let { title, artwork, round = false, byline, details, actions }: Props = $props()
</script>

<section class="hero">
  <div class={['cover', { round }]}><Artwork {artwork} {round} size={240} /></div>
  <div class="text">
    <h1 tabindex="-1">{title}</h1>
    {#if byline}<div class="byline">{@render byline()}</div>{/if}
    <p class="dim">{details}</p>
    <div class="actions">{@render actions()}</div>
  </div>
</section>

<style>
  .hero {
    display: flex;
    gap: 28px;
    align-items: center;
    padding: 4px 0 26px;
  }

  .cover {
    --artwork-radius: 14px;
    flex: none;
    width: clamp(190px, 19vw, 260px);
    border-radius: 14px;
    box-shadow: var(--shadow-raised);
  }

  .cover.round {
    border-radius: 50%;
  }

  .text {
    min-width: 0;
  }

  h1 {
    font-size: var(--text-hero);
    line-height: 1.15;
    letter-spacing: -0.02em;
    overflow-wrap: anywhere;
    text-wrap: balance;
  }

  .byline {
    display: flex;
    gap: 6px;
    align-items: center;
    margin: 4px 0;
    color: var(--accent-text);
    font-size: var(--text-large);
    font-weight: 500;
  }

  .actions {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    align-items: center;
    margin-top: 18px;
  }

  @media (max-width: 599px) {
    .hero {
      flex-direction: column;
      gap: 18px;
      text-align: center;
    }

    .cover {
      width: min(62vw, 260px);
    }

    .byline,
    .actions {
      justify-content: center;
    }
  }
</style>
