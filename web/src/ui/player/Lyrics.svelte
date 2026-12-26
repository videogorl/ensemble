<script lang="ts">
  import { useApp } from '../state/app.svelte'

  let { trackID }: { trackID: string } = $props()
  const handsOffMilliseconds = 4_000
  const app = useApp()
  const lyrics = app.load((library) => library.lyrics(trackID))
  const lines = $derived(lyrics.value ?? [])
  const timed = $derived(lines.some((line) => line.startSeconds !== undefined))
  const active = $derived(lines.findLastIndex((line) => line.startSeconds !== undefined && line.startSeconds <= app.position))
  let root = $state<HTMLElement>()
  let lastTouched = 0

  const touch = () => (lastTouched = performance.now())

  $effect(() => {
    const line = root?.children[active]
    if (!line || performance.now() - lastTouched < handsOffMilliseconds) return
    const calm = matchMedia('(prefers-reduced-motion: reduce)').matches
    line.scrollIntoView({ block: 'center', behavior: calm ? 'auto' : 'smooth' })
  })
</script>

<svelte:window onwheel={touch} ontouchmove={touch} />

{#if lines.length}
  <div class={['lyrics', { timed }]} bind:this={root}>
    {#each lines as line, index}
      {#if line.startSeconds === undefined}
        <p>{line.text}</p>
      {:else}
        <button class={{ active: index === active }}
          aria-current={index === active || undefined}
          onclick={() => app.services.player.seek(line.startSeconds!)}>{line.text || '♪'}</button
        >
      {/if}
    {/each}
  </div>
{:else}
  <p class="empty dim" role="status">
    {lyrics.failed ? 'Lyrics didn’t load.' : lyrics.loaded ? 'No lyrics for this song.' : 'Loading lyrics…'}
  </p>
  {#if lyrics.failed}<button class="chip retry" onclick={lyrics.retry}>Try Again</button>{/if}
{/if}

<style>
  .lyrics {
    display: grid;
    flex: 1;
    align-content: start;
    min-height: 0;
    overflow: auto;
    overscroll-behavior: contain;
    justify-items: start;
    gap: 14px;
    padding: 8px 12px 40px;
    font-size: 1.125rem;
    font-weight: 600;
    line-height: 1.35;
  }

  .timed {
    gap: 18px;
    padding-block: 20vh;
    font-size: clamp(1.25rem, 2.2vw, 1.75rem);
    font-weight: 700;
    letter-spacing: -0.01em;
  }

  button:not(.chip) {
    border-radius: 6px;
    color: var(--dim);
    transition: color 0.25s;
  }

  button.active {
    color: var(--ink);
  }

  .empty {
    padding: 48px 12px;
    text-align: center;
  }

  .retry {
    display: block;
    margin: 0 auto;
  }
</style>
