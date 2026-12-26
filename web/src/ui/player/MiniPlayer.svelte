<script lang="ts">
  import Ellipsis from 'lucide-svelte/icons/ellipsis'
  import List from 'lucide-svelte/icons/list'
  import SkipBack from 'lucide-svelte/icons/skip-back'
  import SkipForward from 'lucide-svelte/icons/skip-forward'
  import Artwork from '../components/Artwork.svelte'
  import { useApp } from '../state/app.svelte'
  import { drawer } from './drawer.svelte'
  import { nowPlayingMenu } from './nowPlayingMenu'
  import PlayGlyph from './PlayGlyph.svelte'
  import Scrubber from './Scrubber.svelte'
  import VolumeControl from './VolumeControl.svelte'

  const app = useApp()
  const { player } = app.services
  const track = $derived(app.currentTrack)
  const playing = $derived(app.player.status === 'playing' || app.player.status === 'loading')

  function openMenu(event: MouseEvent) {
    if (track) app.overlays.openMenu(event, track.title, nowPlayingMenu(app, track, true))
  }

  function openQueue() {
    drawer.open = 'queue'
    app.router.openNowPlaying()
  }
</script>

{#snippet song(title: string, detail: string)}
  <span class="cover" style:view-transition-name={app.nowPlayingVisible ? undefined : 'now-playing-artwork'}>
    <Artwork artwork={track?.artwork} size={40} />
  </span>
  <span class="text">
    <span class="title truncate">{title}</span>
    {#if detail}<span class={['detail truncate', { problem: app.player.problem }]}>{detail}</span>{/if}
  </span>
{/snippet}

<section class="mini" aria-label="Player" oncontextmenu={track && openMenu}>
  {#if track}
    <button class="song" aria-label="Open Now Playing: {track.title}" onclick={() => app.router.openNowPlaying()}>
      {@render song(track.title, app.player.problem ?? track.artist ?? '')}
    </button>
  {:else}
    <div class="song">{@render song('Nothing Playing', '')}</div>
  {/if}
  <div class="wide scrub"><Scrubber /></div>
  <button class="icon-button wide" aria-label="Previous" disabled={!track} onclick={() => player.previous()}>
    <SkipBack size={18} fill="currentColor" />
  </button>
  <button class="icon-button" aria-label={playing ? 'Pause' : 'Play'} disabled={!track} onclick={() => player.toggle()}>
    <PlayGlyph size={20} />
  </button>
  <button class="icon-button" aria-label="Next" disabled={!track} onclick={() => player.next()}>
    <SkipForward size={18} fill="currentColor" />
  </button>
  <span class="wide"><VolumeControl disabled={!track} /></span>
  <button class="icon-button wide" aria-label="Queue" disabled={!track} onclick={openQueue}><List size={18} /></button>
  <button class="icon-button wide" aria-label="Track Actions" aria-haspopup="menu" disabled={!track} onclick={openMenu}>
    <Ellipsis size={18} />
  </button>
</section>

<style>
  .mini {
    position: fixed;
    z-index: 20;
    right: 24px;
    bottom: 18px;
    left: calc(var(--sidebar-width) + 24px);
    display: flex;
    gap: 4px;
    align-items: center;
    max-width: 700px;
    height: var(--player-height);
    margin: auto;
    padding: 0 12px 0 8px;
    border: 1px solid var(--line);
    border-radius: 28px;
    background: var(--glass);
    backdrop-filter: blur(24px) saturate(1.6);
    box-shadow: var(--shadow-raised);
  }

  .song {
    display: flex;
    flex: 0 1 230px;
    gap: 10px;
    align-items: center;
    min-width: 0;
    border-radius: 20px 8px 8px 20px;
  }

  .cover {
    --artwork-radius: 8px;
    flex: none;
    width: 40px;
    border-radius: 8px;
  }

  .text {
    display: grid;
    min-width: 0;
  }

  .title {
    font-weight: 600;
  }

  .detail {
    color: var(--glass-dim);
  }

  .detail.problem {
    color: var(--warning);
  }

  .scrub {
    display: flex;
    flex: 1;
    min-width: 60px;
    margin: 0 12px;
  }

  @media (max-width: 767px) {
    .mini {
      right: 12px;
      bottom: calc(78px + env(safe-area-inset-bottom));
      left: 12px;
      gap: 0;
    }

    .song {
      flex: 1;
    }

    .wide {
      display: none;
    }
  }
</style>
