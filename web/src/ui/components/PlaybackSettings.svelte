<script lang="ts">
  import { isStreamingQuality, streamingBitrate } from '../../lib/library/streamingQuality'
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
      class="pill"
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
</section>

<style>
  select {
    display: block;
    max-width: 60%;
    color: var(--ink);
    background: var(--fill);
  }
</style>
