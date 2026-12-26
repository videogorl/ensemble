<script lang="ts">
  import { useApp } from '../state/app.svelte'
  import { clock } from '../state/format'
  import Range from './Range.svelte'

  let { times = false, levels = [] }: { times?: boolean; levels?: number[] } = $props()
  const app = useApp()
  let dragged = $state<number>()
  const duration = $derived(app.player.durationSeconds)
  const shown = $derived(Math.min(dragged ?? app.position, duration))

  function commit(seconds: number) {
    app.services.player.seek(seconds)
    dragged = undefined
  }
</script>

<div class="scrubber">
  <div class="position">
    {#if levels.length}
      <div class="waveform" aria-hidden="true">
        {#each levels as level, index (index)}
          <span class={{ played: shown >= (index / levels.length) * duration }} style:block-size={`${level * 100}%`}></span>
        {/each}
      </div>
    {/if}
    <Range
      label="Position"
      value={shown}
      max={duration}
      valueText="{clock(shown)} of {clock(duration)}"
      disabled={!duration}
      decorated={levels.length > 0}
      oninput={(seconds) => (dragged = seconds)}
      onchange={commit}
    />
  </div>
  {#if times}
    <div class="times" aria-hidden="true"><span>{clock(shown)}</span><span>-{clock(duration - shown)}</span></div>
  {/if}
</div>

<style>
  .scrubber {
    flex: 1;
    min-width: 0;
  }

  .position {
    position: relative;
  }

  .waveform {
    position: absolute;
    display: flex;
    align-items: center;
    gap: 1px;
    inset: 3px 6px;
    pointer-events: none;
  }

  .waveform span {
    flex: 1;
    min-width: 0;
    border-radius: 1px;
    background: var(--range-rest, var(--fill-strong));
  }

  .waveform span.played {
    background: var(--range-fill, var(--accent-text));
  }

  .position :global(input) {
    position: relative;
  }

  .times {
    display: flex;
    justify-content: space-between;
    color: var(--dim);
    font-size: var(--text-caption);
    font-variant-numeric: tabular-nums;
  }
</style>
