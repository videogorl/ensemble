<script lang="ts">
  import CircleAlert from 'lucide-svelte/icons/circle-alert'
  import CloudOff from 'lucide-svelte/icons/cloud-off'
  import WifiOff from 'lucide-svelte/icons/wifi-off'
  import { online } from 'svelte/reactivity/window'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  const library = $derived(app.library)
  const failed = $derived(library.sources.some((source) => source.enabled && source.status === 'failed'))
  const share = $derived(library.progress?.total ? library.progress.loaded / library.progress.total : undefined)
</script>

{#if online.current === false}
  <div class="banner" role="status"><WifiOff size={16} /><span>You’re offline. Some songs may not play.</span></div>
{:else if app.cloud.phase === 'signedOut' || app.cloud.phase === 'paused'}
  <div class="banner" role="status">
    <CloudOff size={16} />
    <span>{app.cloud.problem ?? 'iCloud isn’t connected.'}</span>
    <button class="pill" onclick={() => app.attempt(app.services.cloud.signIn(), 'Couldn’t sign in to iCloud. Try again.')}>
      Sign In
    </button>
  </div>
{:else if library.phase === 'loading'}
  <div class="banner">
    <span id="loading-label">Getting your music…</span>
    <progress aria-labelledby="loading-label" value={share}></progress>
    {#if library.progress}
      <span class="dim">{library.progress.loaded.toLocaleString()} of {library.progress.total.toLocaleString()}</span>
    {/if}
  </div>
{:else if failed}
  <div class="banner" role="status">
    <CircleAlert size={16} />
    <span>Some music couldn’t be updated. You’re seeing what was here before.</span>
    <button class="pill" onclick={() => app.attempt(app.services.library.refresh(), 'That didn’t work. Try again later.')}>
      Try Again
    </button>
  </div>
{/if}

<style>
  .banner {
    display: flex;
    gap: 10px;
    align-items: center;
    min-height: 44px;
    margin-top: 12px;
    padding: 5px 6px 5px 14px;
    border-radius: 12px;
    background: var(--fill);
  }

  .banner > span:not(.dim) {
    flex: 1;
  }

  #loading-label,
  .dim {
    white-space: nowrap;
  }

  progress {
    flex: 2;
    min-width: 40px;
    max-width: 280px;
    height: 6px;
    overflow: hidden;
    border: 0;
    border-radius: 3px;
    background: var(--fill-strong);
    appearance: none;
  }

  progress::-webkit-progress-bar {
    background: var(--fill-strong);
  }

  progress::-webkit-progress-value {
    background: var(--accent-fill);
  }

  progress::-moz-progress-bar {
    background: var(--accent-fill);
  }

  .dim {
    padding-right: 8px;
    font-variant-numeric: tabular-nums;
  }
</style>
