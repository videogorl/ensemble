<script lang="ts">
  import { isStreamingQuality, streamingBitrate } from '../../lib/library/streamingQuality'
  import Switch from './Switch.svelte'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  const labels = { original: 'Original', high: 'High', medium: 'Medium', low: 'Low' } as const
  const qualities = Object.keys(labels).filter(isStreamingQuality)
</script>

<section aria-labelledby="playback-settings">
  <h2 id="playback-settings">Playback</h2>
  <div class="row">
    <label class="text" for="streaming-quality"><b>Streaming Quality</b></label>
    <select
      id="streaming-quality"
      value={app.player.streamingQuality}
      onchange={event => {
        const value = event.currentTarget.value
        if (isStreamingQuality(value)) app.services.player.setStreamingQuality(value)
      }}
    >
      {#each qualities as quality (quality)}
        <option value={quality}>{labels[quality]}{streamingBitrate[quality] ? ` (${streamingBitrate[quality]} kbps)` : ''}</option>
      {/each}
    </select>
  </div>
  <div class="row">
    <div class="text"><b>Smart Shuffle</b><span class="dim">Shuffle similar songs together</span></div>
    <Switch label="Smart Shuffle" checked={app.player.smartShuffle} onchange={enabled => app.services.player.setSmartShuffle(enabled)} />
  </div>
  <button class="text-button" onclick={() => (app.overlays.customizingActions = true)}>Now Playing Actions…</button>
</section>

<style>
  select {
    max-width: 60%;
  }
</style>
