<script lang="ts">
  import ChevronLeft from 'lucide-svelte/icons/chevron-left'
  import type { Snippet } from 'svelte'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'

  interface Props {
    title: string
    backTo?: string
    titleInPage?: boolean
    actions?: Snippet
  }

  let { title, backTo, titleInPage = false, actions }: Props = $props()
  const app = useApp()
  const onSettings = $derived(app.router.path === paths.settings)
  const initial = $derived((app.library.accounts[0]?.name ?? '').trim().charAt(0).toUpperCase())
</script>

<svelte:head><title>{title ? `${title} · Ensemble` : 'Ensemble'}</title></svelte:head>

<header>
  {#if backTo && !app.browseSection}
    <button class="icon-button back" aria-label="Back" onclick={() => app.router.back(backTo)}>
      <ChevronLeft size={22} />
    </button>
  {/if}
  {#if titleInPage}<span class="space"></span>{:else}<h1 class="truncate" tabindex="-1">{title}</h1>{/if}
  {@render actions?.()}
  {#if !app.signedOut}
    <a class="account" href={paths.settings} aria-label="Settings"><span class={{ initial }}>{initial}</span></a>
  {:else if !onSettings}
    <a class="pill primary" href={paths.settings}>Sign In</a>
  {/if}
</header>

<style>
  header {
    position: sticky;
    z-index: 5;
    top: 0;
    display: flex;
    gap: 6px;
    align-items: center;
    height: var(--header-height);
    margin-inline: calc(-1 * var(--gutter));
    padding-inline: var(--gutter);
    background: color-mix(in srgb, var(--background) 94%, transparent);
    backdrop-filter: blur(20px);
  }

  h1 {
    flex: 1;
    font-size: var(--text-title);
    font-weight: 700;
    letter-spacing: -0.015em;
  }

  .space {
    flex: 1;
  }

  .back {
    margin-left: -8px;
  }

  .account {
    display: grid;
    place-items: center;
    width: var(--control);
    height: var(--control);
    margin-right: calc((28px - var(--control)) / 2);
    border-radius: 50%;
  }

  .account span {
    display: grid;
    place-items: center;
    width: 28px;
    height: 28px;
    border-radius: 50%;
    background: var(--fill-strong);
    font-size: var(--text-small);
    font-weight: 600;
  }

  .account .initial {
    background: var(--accent-fill);
    color: var(--on-accent);
  }

  @media (prefers-reduced-transparency: reduce) {
    header {
      background: var(--background);
      backdrop-filter: none;
    }
  }
</style>
