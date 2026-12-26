<script lang="ts">
  import Music from 'lucide-svelte/icons/music'
  import type { ArtworkRef } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'

  interface Props {
    artwork?: ArtworkRef
    size: number
    round?: boolean
  }

  let { artwork, size, round = false }: Props = $props()
  const app = useApp()
  const url = $derived(artwork && app.artworkURL(artwork, size))
  let broken = $derived.by(() => {
    void url
    return false
  })
</script>

<span class={['artwork', { round }]}>
  <Music size="38%" strokeWidth={1.5} />
  {#if url && !broken}
    <img src={url} alt="" decoding="async" draggable="false" onerror={() => (broken = true)} />
  {/if}
</span>

<style>
  .artwork {
    display: grid;
    place-items: center;
    flex: none;
    width: 100%;
    aspect-ratio: 1;
    overflow: hidden;
    border-radius: var(--artwork-radius, 10px);
    background: var(--fill-strong);
    color: var(--dim);
  }

  .artwork > :global(*) {
    grid-area: 1 / 1;
  }

  .round {
    border-radius: 50%;
  }

  img {
    display: block;
    width: 100%;
    height: 100%;
    object-fit: cover;
  }
</style>
