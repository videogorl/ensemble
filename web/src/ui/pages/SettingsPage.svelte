<script lang="ts">
  import Check from 'lucide-svelte/icons/check'
  import type { SourceRow } from '../../lib/contract'
  import Dialog from '../components/Dialog.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import Switch from '../components/Switch.svelte'
  import { accents } from '../state/accent'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  const { library, cloud } = app.services
  let confirming = $state<'signOut' | 'disconnect'>()
  const servers = $derived([...Map.groupBy(app.library.sources, (source) => source.server)])
  const refreshing = $derived(app.library.sources.some((source) => source.status === 'loading'))

  function describe(source: SourceRow) {
    if (!source.enabled) return 'Off'
    if (source.status === 'failed') return `Couldn’t update. ${source.problem ?? ''}`
    return { waiting: 'Waiting', loading: 'Updating…', ready: 'Up to date' }[source.status]
  }

  function confirm() {
    void (confirming === 'signOut' ? app.signOut() : app.disconnectPlex())
    confirming = undefined
  }

  $effect(() => void app.router.contentReady())
</script>

<PageHeader title="Settings" />
<div class="settings">
  <section aria-labelledby="account">
    <h2 id="account">Account</h2>
    {#if app.cloud.phase !== 'unavailable'}
      <div class="row">
        <div class="text">
          <b>iCloud</b>
          <span class="dim">Keeps your settings the same everywhere and brings in Shared Playlists</span>
          {#if app.cloud.problem}<span class="problem">{app.cloud.problem}</span>{/if}
        </div>
        {#if app.cloud.phase === 'signedOut' || app.cloud.phase === 'paused'}
          <button
            class="pill primary"
            onclick={() => app.attempt(cloud.signIn(), 'Couldn’t sign in to iCloud. Try again.')}
          >Sign In</button>
        {/if}
        <button class="pill" onclick={() => (confirming = 'signOut')}>Sign Out</button>
      </div>
    {/if}
    <div class="row">
      <div class="text"><b>Plex</b><span class="dim">{app.library.accountName ?? 'Connected'}</span></div>
      <button class="pill" onclick={() => (confirming = 'disconnect')}>Disconnect</button>
    </div>
  </section>

  <section aria-labelledby="libraries">
    <h2 id="libraries">Libraries</h2>
    <p class="dim">Choose which music shows up in Ensemble.</p>
    {#each servers as [server, sources] (server)}
      <h3>{server}</h3>
      {#each sources as source (source.key)}
        <div class="row">
          <div class="text">
            <b>{source.library}</b>
            <span class={source.enabled && source.status === 'failed' ? 'problem' : 'dim'}>{describe(source)}</span>
          </div>
          <Switch
            label="{source.library} on {server}"
            checked={source.enabled}
            onchange={(enabled) =>
              app.attempt(library.setSourceEnabled(source.key, enabled), 'Couldn’t change that library. Try again.')}
          />
        </div>
      {/each}
    {/each}
    <button
      class="pill update"
      disabled={refreshing}
      onclick={() => app.attempt(library.refresh(), 'Couldn’t update your music. Try again.')}
    >
      {refreshing ? 'Updating…' : 'Update Now'}
    </button>
  </section>

  <section aria-labelledby="accent">
    <h2 id="accent">Accent color</h2>
    <div class="accents" role="radiogroup" aria-labelledby="accent">
      {#each accents as { id, name, hex } (id)}
        <label title={name}>
          <input
            class="visually-hidden"
            type="radio"
            name="accent"
            value={id}
            checked={app.cloud.accent === id}
            onchange={() => app.attempt(cloud.setAccent(id), 'Couldn’t save that color. Try again.')}
          />
          <span class="swatch" style:background={hex}>
            {#if app.cloud.accent === id}<Check size={18} strokeWidth={3} />{/if}
          </span>
          {name}
        </label>
      {/each}
    </div>
  </section>
</div>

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
  .settings {
    max-width: 620px;
  }

  section + section {
    margin-top: 36px;
  }

  h2 {
    margin-bottom: 6px;
    font-size: var(--text-section);
  }

  h3 {
    margin-top: 16px;
    color: var(--dim);
    font-size: var(--text-small);
    font-weight: 600;
  }

  .row {
    display: flex;
    gap: 16px;
    align-items: center;
    min-height: 58px;
    padding: 9px 0;
    border-bottom: 1px solid var(--line);
  }

  .text {
    display: grid;
    flex: 1;
    min-width: 0;
  }

  b {
    font-weight: 600;
  }

  .problem {
    color: var(--warning);
  }

  .update {
    margin-top: 16px;
  }

  .accents {
    display: flex;
    flex-wrap: wrap;
    gap: 12px 6px;
    margin-top: 12px;
  }

  label {
    display: grid;
    gap: 5px;
    justify-items: center;
    width: 60px;
    font-size: var(--text-small);
    cursor: pointer;
  }

  .swatch {
    display: grid;
    place-items: center;
    width: 36px;
    height: 36px;
    border-radius: 50%;
    color: var(--on-accent);
  }

  input:checked + .swatch {
    outline: 2px solid var(--ink);
    outline-offset: 2px;
  }

  input:focus-visible + .swatch {
    outline: 3px solid var(--accent-text);
    outline-offset: 3px;
  }

  .buttons {
    display: flex;
    gap: 8px;
    justify-content: flex-end;
    margin-top: 20px;
  }
</style>
