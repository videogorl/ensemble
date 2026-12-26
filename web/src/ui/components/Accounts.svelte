<script lang="ts">
  import type { PlexAccountRow, PlexSignIn } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import Dialog from './Dialog.svelte'

  const app = useApp()
  const { library, cloud } = app.services
  let confirming = $state<'signOut' | 'disconnect'>()
  let signIn = $state.raw<PlexSignIn>()
  let starting = $state(false)
  let problem = $state('')

  const accounts = $derived(app.library.accounts)
  const waiting = $derived(app.cloud.knownPlexAccounts.filter(({ id }) => !accounts.some((account) => account.id === id)))
  const iCloudDetail = $derived(
    app.cloud.signInRequired
      ? 'Start here. It brings in your settings and Shared Playlists.'
      : 'Keeps your settings the same everywhere and brings in Shared Playlists',
  )

  async function connect() {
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

  function confirm() {
    void (confirming === 'signOut' ? app.signOut() : app.disconnectPlex())
    confirming = undefined
  }
</script>

{#snippet connectButton(label: string)}
  <button class="pill primary" disabled={starting || app.cloud.signInRequired} onclick={connect}>
    {starting ? 'Opening…' : label}
  </button>
{/snippet}

{#snippet waitingRow(account: PlexAccountRow)}
  <div class="row">
    <div class="text"><b>{account.name}</b><span class="dim">Plex · Added on another device</span></div>
    {@render connectButton('Sign In')}
  </div>
{/snippet}

<section aria-labelledby="accounts">
  <h2 id="accounts">Accounts</h2>
  {#if app.cloud.phase !== 'unavailable'}
    <div class="row">
      <div class="text">
        <b>iCloud</b>
        <span class="dim">{iCloudDetail}</span>
        {#if app.cloud.problem}<span class="problem" role="alert">{app.cloud.problem}</span>{/if}
      </div>
      {#if app.cloud.phase !== 'signedIn'}
        <button
          class="pill primary"
          disabled={app.cloud.phase === 'opening'}
          onclick={() => app.attempt(cloud.signIn(), 'Couldn’t sign in to iCloud. Try again.')}
        >{app.cloud.phase === 'opening' ? 'Signing In…' : 'Sign In'}</button>
      {/if}
      {#if !app.cloud.signInRequired}
        <button class="pill" onclick={() => (confirming = 'signOut')}>Sign Out</button>
      {/if}
    </div>
  {/if}

  {#each accounts as account (account.id)}
    <div class="row">
      <div class="text"><b>{account.name}</b><span class="dim">Plex</span></div>
      <button class="pill" onclick={() => (confirming = 'disconnect')}>Disconnect</button>
    </div>
  {/each}
  {#if signIn}
    <div class="row">
      <div class="text" role="status">
        <b>Finish on the Plex page</b>
        <span class="dim">Didn’t open? <a href={signIn.link} target="_blank" rel="noopener">Open it again</a></span>
      </div>
      <button class="pill" onclick={signIn.cancel}>Cancel</button>
    </div>
  {:else}
    {#each waiting as account (account.id)}{@render waitingRow(account)}{/each}
    {#if !accounts.length && !waiting.length}
      <div class="row">
        <div class="text">
          <b class={{ dim: app.cloud.signInRequired }}>Plex</b>
          <span class="dim">{app.cloud.signInRequired ? 'Next, connect the music you play' : 'Where your music plays from'}</span>
        </div>
        {@render connectButton('Connect')}
      </div>
    {/if}
  {/if}
  {#if problem}<p class="problem" role="alert">{problem}</p>{/if}
</section>

{#if confirming}
  <Dialog title={confirming === 'signOut' ? 'Sign out of Ensemble?' : 'Disconnect Plex?'} onclose={() => (confirming = undefined)}>
    <p>
      {confirming === 'signOut'
        ? 'Your music and settings go away from this browser. Nothing is deleted from iCloud or Plex.'
        : 'Your music goes away from this browser. Nothing is deleted from Plex.'}
    </p>
    <div class="buttons">
      <button class="pill" onclick={() => (confirming = undefined)}>Cancel</button>
      <button class="pill primary" onclick={confirm}>{confirming === 'signOut' ? 'Sign Out' : 'Disconnect'}</button>
    </div>
  </Dialog>
{/if}

<style>
  a {
    color: var(--accent-text);
    text-decoration: underline;
    text-underline-offset: 2px;
  }

  p.problem {
    margin-top: 10px;
  }

  .buttons {
    display: flex;
    gap: 8px;
    justify-content: flex-end;
    margin-top: 20px;
  }
</style>
