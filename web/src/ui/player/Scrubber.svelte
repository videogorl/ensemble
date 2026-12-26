<script lang="ts">
  import { useApp } from '../state/app.svelte'
  import { clock } from '../state/format'
  import Range from './Range.svelte'

  let { times = false }: { times?: boolean } = $props()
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
  <Range
    label="Position"
    value={shown}
    max={duration}
    valueText="{clock(shown)} of {clock(duration)}"
    disabled={!duration}
    oninput={(seconds) => (dragged = seconds)}
    onchange={commit}
  />
  {#if times}
    <div class="times" aria-hidden="true"><span>{clock(shown)}</span><span>-{clock(duration - shown)}</span></div>
  {/if}
</div>

<style>
  .scrubber {
    flex: 1;
    min-width: 0;
  }

  .times {
    display: flex;
    justify-content: space-between;
    color: var(--dim);
    font-size: var(--text-caption);
    font-variant-numeric: tabular-nums;
  }
</style>
