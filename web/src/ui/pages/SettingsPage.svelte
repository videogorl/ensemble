<script lang="ts">
  import Check from 'lucide-svelte/icons/check'
  import type { SourceRow } from '../../lib/contract'
  import About from '../components/About.svelte'
  import Accounts from '../components/Accounts.svelte'
  import PlaybackSettings from '../components/PlaybackSettings.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import Switch from '../components/Switch.svelte'
  import { accents } from '../state/accent'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  const { library, cloud } = app.services
  const servers = $derived([...Map.groupBy(app.library.sources, (source) => source.server)])
  const refreshing = $derived(app.library.sources.some((source) => source.status === 'loading'))

  function describe(source: SourceRow) {
    if (!source.enabled) return 'Off'
    if (source.status === 'failed') return `Couldn’t update. ${source.problem ?? ''}`
    return { waiting: 'Waiting', loading: 'Updating…', ready: 'Up to date' }[source.status]
  }

  $effect(() => void app.router.contentReady())
</script>

<PageHeader title="Settings" />
<div class="settings">
  <Accounts />
  <PlaybackSettings />

  {#if servers.length}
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
  {/if}

  {#if !app.cloud.signInRequired}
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
  {/if}

  <About />
</div>

<style>
  .settings {
    max-width: 620px;
  }

  .settings :global(section + section) {
    margin-top: 36px;
  }

  .settings :global(h2) {
    margin-bottom: 6px;
    font-size: var(--text-section);
  }

  h3 {
    margin-top: 16px;
    color: var(--dim);
    font-size: var(--text-small);
    font-weight: 600;
  }

  .settings :global(.row) {
    display: flex;
    gap: 16px;
    align-items: center;
    min-height: 58px;
    padding: 9px 0;
    border-bottom: 1px solid var(--line);
  }

  .settings :global(.text) {
    display: grid;
    flex: 1;
    min-width: 0;
  }

  .settings :global(b) {
    font-weight: 600;
  }

  .settings :global(.problem) {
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

  @media (max-width: 767px) {
    .accents {
      display: grid;
      grid-template-columns: repeat(7, minmax(0, 1fr));
      gap: 0;
    }

    label {
      width: auto;
      min-height: 60px;
      font-size: var(--text-caption);
    }
  }
</style>
