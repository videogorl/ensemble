<script lang="ts">
  import type { Snippet } from 'svelte'
  import MiniPlayer from '../player/MiniPlayer.svelte'
  import { useApp } from '../state/app.svelte'
  import ReplaceQueueDialog from './ReplaceQueueDialog.svelte'
  import Sidebar from './Sidebar.svelte'
  import StatusBanner from './StatusBanner.svelte'
  import TabBar from './TabBar.svelte'

  let { children }: { children: Snippet } = $props()
  const app = useApp()
</script>

<div class="shell" inert={app.nowPlayingVisible}>
  <a class="skip" href="#content" target="_self">Skip to content</a>
  <Sidebar />
  <main id="content" tabindex="-1">
    <StatusBanner />
    {@render children()}
  </main>
  <MiniPlayer />
  <TabBar />
</div>
{#if app.pendingQueueReplacement}<ReplaceQueueDialog />{/if}

<style>
  main {
    min-height: 100dvh;
    margin-left: var(--sidebar-width);
    padding: 0 var(--gutter) var(--player-clearance);
    padding-right: max(var(--gutter), env(safe-area-inset-right));
  }

  main:focus {
    outline: none;
  }

  .skip {
    position: fixed;
    z-index: 30;
    top: 8px;
    left: 8px;
    padding: 8px 14px;
    border-radius: 8px;
    background: var(--accent-fill);
    color: var(--on-accent);
    transform: translateY(-60px);
  }

  .skip:focus {
    transform: none;
  }
</style>
