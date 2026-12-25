<script lang="ts">
  import Check from 'lucide-svelte/icons/check'
  import CloudIcon from 'lucide-svelte/icons/cloud'
  import Disc from 'lucide-svelte/icons/disc-3'
  import type { PlexSignIn } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  const { library, cloud } = app.services
  let signIn = $state.raw<PlexSignIn>()
  let starting = $state(false)
  let problem = $state('')

  async function startPlex() {
    const plexWindow = open('', '_blank')
    starting = true
    problem = ''
    let cancelled = false
    try {
      const started = await library.signIn()
      signIn = { ...started, cancel: () => ((cancelled = true), started.cancel()) }
      plexWindow?.location.replace(started.link)
      await started.finished
    } catch {
      if (!cancelled) problem = 'Connecting to Plex didn’t work. Try again.'
    } finally {
      plexWindow?.close()
      signIn = undefined
      starting = false
    }
  }
</script>

<svelte:head><title>Ensemble</title></svelte:head>

<main>
  <div class="column">
    <img src="/icon.svg" alt="" width="72" height="72" />
    <h1>Your music, in this browser</h1>
    <p class="lead dim">
      {app.cloud.phase === 'unavailable'
        ? 'Connect Plex and start playing.'
        : 'Sign in with iCloud, then connect Plex once in this browser.'}
    </p>

    {#if app.cloud.phase !== 'unavailable'}
      <section>
        <CloudIcon size={24} strokeWidth={1.6} />
        <div class="text">
          <h2>iCloud</h2>
          <p class="dim">Your settings and Shared Playlists</p>
          {#if app.cloud.problem}<p class="problem" role="alert">{app.cloud.problem}</p>{/if}
        </div>
        {#if app.cloud.phase === 'signedIn'}
          <span class="done"><Check size={18} />Signed In</span>
        {:else}
          <button
            class="pill primary"
            disabled={app.cloud.phase === 'opening'}
            onclick={() => app.attempt(cloud.signIn(), 'Couldn’t sign in to iCloud. Try again.')}
          >
            {app.cloud.phase === 'opening' ? 'Signing In…' : 'Sign In'}
          </button>
        {/if}
      </section>
    {/if}

    <section class={{ waiting: app.cloud.signInRequired }}>
      <Disc size={24} strokeWidth={1.6} />
      <div class="text">
        <h2>Plex</h2>
        <p class="dim" role="status">
          {#if signIn}
            Finish connecting on the Plex page.
            <a href={signIn.link} target="_blank" rel="noopener">Open it again</a>
          {:else}Where your music plays from{/if}
        </p>
        {#if problem}<p class="problem" role="alert">{problem}</p>{/if}
      </div>
      {#if app.library.phase !== 'signedOut'}
        <span class="done"><Check size={18} />Connected</span>
      {:else if signIn}
        <button class="pill" onclick={signIn.cancel}>Cancel</button>
      {:else}
        <button class="pill primary" disabled={starting || app.cloud.signInRequired} onclick={startPlex}>
          {starting ? 'Opening…' : 'Connect'}
        </button>
      {/if}
    </section>
  </div>
</main>

<style>
  main {
    display: grid;
    place-items: center;
    min-height: 100dvh;
    padding: 28px;
  }

  .column {
    width: 100%;
    max-width: 440px;
  }

  img {
    display: block;
    border-radius: 17px;
  }

  h1 {
    margin: 22px 0 8px;
    font-size: 1.75rem;
    line-height: 1.15;
    letter-spacing: -0.02em;
    text-wrap: balance;
  }

  .lead {
    margin-bottom: 26px;
    font-size: 0.9375rem;
    text-wrap: pretty;
  }

  section {
    display: flex;
    gap: 14px;
    align-items: center;
    min-height: 76px;
    padding: 14px 0;
    border-top: 1px solid var(--line);
  }

  section > :global(.lucide) {
    color: var(--accent-text);
  }

  .text {
    flex: 1;
  }

  h2 {
    font-size: 0.9375rem;
  }

  .waiting > :global(.lucide),
  .waiting .text {
    opacity: 0.55;
  }

  a {
    color: var(--accent-text);
    text-decoration: underline;
    text-underline-offset: 2px;
  }

  .problem {
    color: var(--warning);
  }

  .done {
    display: flex;
    gap: 6px;
    align-items: center;
    color: var(--accent-text);
    font-weight: 600;
  }
</style>
