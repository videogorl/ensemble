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
    if (plexWindow) plexWindow.opener = null
    starting = true
    problem = ''
    let cancelled = false
    try {
      const started = await library.signIn()
      signIn = { ...started, cancel: () => ((cancelled = true), started.cancel()) }
      plexWindow?.location.replace(started.link)
      await started.finished
    } catch {
      plexWindow?.close()
      if (!cancelled) problem = 'Signing in to Plex didn’t work. Try again.'
    } finally {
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
    <p class="lead dim">Sign in to Plex and start playing. Ensemble has no account of its own.</p>

    <section>
      <Disc size={24} strokeWidth={1.6} />
      <div class="text">
        <h2>Plex</h2>
        <p class="dim" role="status">
          {#if signIn}
            Finish signing in on the Plex page.
            <a href={signIn.link} target="_blank" rel="noopener">Open it again</a>
          {:else}Your music library{/if}
        </p>
        {#if problem}<p class="problem" role="alert">{problem}</p>{/if}
      </div>
      {#if signIn}
        <button class="pill" onclick={signIn.cancel}>Cancel</button>
      {:else}
        <button class="pill primary" disabled={starting} onclick={startPlex}>{starting ? 'Opening…' : 'Sign In'}</button>
      {/if}
    </section>

    {#if app.cloud.phase !== 'unavailable'}
      <section>
        <CloudIcon size={24} strokeWidth={1.6} />
        <div class="text">
          <h2>iCloud <span class="dim">Optional</span></h2>
          <p class="dim">Your settings and Shared Playlists</p>
          {#if app.cloud.problem}<p class="problem">{app.cloud.problem}</p>{/if}
        </div>
        {#if app.cloud.phase === 'signedIn'}
          <span class="done"><Check size={18} />Signed In</span>
        {:else}
          <button
            class="pill"
            disabled={app.cloud.phase === 'opening'}
            onclick={() => app.attempt(cloud.signIn(), 'Couldn’t sign in to iCloud. Try again.')}
          >
            {app.cloud.phase === 'opening' ? 'Signing In…' : 'Sign In'}
          </button>
        {/if}
      </section>
    {/if}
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

  h2 span {
    font-weight: 400;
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
