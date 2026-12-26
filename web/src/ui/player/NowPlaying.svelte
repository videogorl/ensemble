<script lang="ts">
  import ChevronDown from 'lucide-svelte/icons/chevron-down'
  import Ellipsis from 'lucide-svelte/icons/ellipsis'
  import HeartOff from 'lucide-svelte/icons/heart-off'
  import List from 'lucide-svelte/icons/list'
  import Quote from 'lucide-svelte/icons/message-square-quote'
  import Repeat from 'lucide-svelte/icons/repeat'
  import Repeat1 from 'lucide-svelte/icons/repeat-1'
  import Shuffle from 'lucide-svelte/icons/shuffle'
  import SkipBack from 'lucide-svelte/icons/skip-back'
  import SkipForward from 'lucide-svelte/icons/skip-forward'
  import { fade } from 'svelte/transition'
  import type { RepeatMode, TrackRow } from '../../lib/contract'
  import Artwork from '../components/Artwork.svelte'
  import { useApp } from '../state/app.svelte'
  import { morph } from '../state/morph'
  import { Resource } from '../state/resource.svelte'
  import { paths } from '../state/paths'
  import { drawer, type Drawer } from './drawer.svelte'
  import Lyrics from './Lyrics.svelte'
  import PlayGlyph from './PlayGlyph.svelte'
  import { nowPlayingMenu } from './nowPlayingMenu'
  import Queue from './Queue.svelte'
  import { scanOnHold } from './scan'
  import Scrubber from './Scrubber.svelte'
  import VolumeControl from './VolumeControl.svelte'

  let { track }: { track: TrackRow } = $props()
  const nextRepeat: Record<RepeatMode, RepeatMode> = { off: 'all', all: 'one', one: 'off' }
  const repeatNames: Record<RepeatMode, string> = { off: 'off', all: 'all songs', one: 'this song' }

  const app = useApp()
  const { player } = app.services
  const playback = $derived(app.player)
  const waveform = new Resource(async () => {
    const id = playback.streamTrack?.id
    if (!id) return { id, samples: [] }
    const samples = await app.services.library.waveform(id).catch(() => [])
    return { id, samples }
  })
  const levels = $derived(waveform.value?.id === playback.streamTrack?.id ? waveform.value?.samples : undefined)
  const playing = $derived(playback.status === 'playing' || playback.status === 'loading')
  const exact = $derived(playback.streamTrack ?? track)
  const rating = $derived(app.rating(exact))
  const menu = $derived(nowPlayingMenu(app, track))
  const buttons = $derived.by(() => {
    const items = menu.flat()
    return app.cloud.actions.flatMap(id => {
      const item = items.find(item => item.action === id)
      return item?.icon ? [{ ...item, icon: item.icon }] : []
    })
  })
  const backdrop = $derived(track.artwork && app.artworkURL(track.artwork, 120))
  let dialog = $state<HTMLElement>()
  let closeButton = $state<HTMLElement>()

  $effect(() => {
    const opener = document.activeElement
    const openedByKeyboard = opener?.matches(':focus-visible')
    const target = openedByKeyboard ? closeButton : dialog
    target?.focus({ preventScroll: true })
    return () => {
      if (opener instanceof HTMLElement) requestAnimationFrame(() => opener.focus({ preventScroll: true }))
    }
  })

  function scan(direction: number) {
    if (!playback.durationSeconds || playback.status !== 'playing') return false
    const target = Math.min(playback.durationSeconds - 0.25, Math.max(0, app.position + direction * 3))
    player.seek(Math.max(0, target))
    return true
  }

  const toggleDrawer = (name: Drawer) => morph(() => (drawer.open = drawer.open === name ? undefined : name))
  const openMenu = (event: MouseEvent) =>
    app.overlays.openMenu(event, track.title, menu)
</script>

<div
  class={['now-playing', { 'with-drawer': drawer.open }]}
  role="dialog"
  aria-modal="true"
  aria-label="Now Playing"
  tabindex="-1"
  bind:this={dialog}
>
  {#key backdrop}
    <div class="backdrop" transition:fade={{ duration: 600 }}>
      {#if backdrop}<img src={backdrop} alt="" />{/if}
    </div>
  {/key}

  <button
    class="close icon-button"
    aria-label="Close Now Playing"
    bind:this={closeButton}
    onclick={() => app.router.closeNowPlaying()}
  >
    <ChevronDown size={22} />
  </button>

  <div class="cover">
    <div class={['art', { resting: !playing }]} style:view-transition-name="now-playing-artwork">
      <Artwork artwork={track.artwork} size={520} />
    </div>
  </div>

  <div class="titles">
    <div class="album truncate">
      {#if track.albumID}<a href={paths.album(track.albumID)}>{track.album}</a>{:else}{track.album ?? ''}{/if}&nbsp;
    </div>
    <h2 class="truncate">{track.title}</h2>
    <div class="artist truncate">
      {#if track.artistID}<a href={paths.artist(track.artistID)}>{track.artist}</a>{:else}{track.artist ?? ''}{/if}&nbsp;
    </div>
  </div>

  <div class="controls">
    <Scrubber times {levels} />
    <p class="problem" role="status">{playback.problem ?? ''}</p>
    <div class="transport">
      <button
        class="mode icon-button"
        aria-pressed={playback.repeat !== 'off'}
        aria-label="Repeat: {repeatNames[playback.repeat]}"
        onclick={() => player.setRepeat(nextRepeat[playback.repeat])}
      >
        {#if playback.repeat === 'one'}<Repeat1 size={20} />{:else}<Repeat size={20} />{/if}
      </button>
      <button class="skip" {@attach scanOnHold(() => scan(-1))} aria-label="Previous" onclick={() => player.previous()}>
        <SkipBack size={28} fill="currentColor" />
      </button>
      <button class="play" aria-label={playing ? 'Pause' : 'Play'} onclick={() => player.toggle()}>
        <PlayGlyph size={44} />
      </button>
      <button class="skip" {@attach scanOnHold(() => scan(1))} aria-label="Next" onclick={() => player.next()}>
        <SkipForward size={28} fill="currentColor" />
      </button>
      <button
        class="mode icon-button"
        aria-pressed={playback.shuffled}
        aria-label="Shuffle"
        onclick={() => player.setShuffled(!playback.shuffled)}
      >
        <Shuffle size={20} />
      </button>
    </div>
    <div class="bar">
      <button class="circle" aria-label="Queue" aria-pressed={drawer.open === 'queue'} onclick={() => toggleDrawer('queue')}>
        <List size={20} />
      </button>
      <div class="capsule">
        <VolumeControl />
        {#each buttons as item (item.action)}
          {const favorite = $derived(item.action === 'favorite')}
          {const Icon = $derived(favorite && rating === 'disliked' ? HeartOff : item.icon)}
          <button
            class="icon-button"
            aria-label={item.label}
            title={item.label}
            aria-pressed={item.checked}
            onclick={() => favorite ? app.toggleFavorite(exact) : item.run()}
          >
            <Icon size={19} fill={favorite && item.checked ? 'currentColor' : 'none'} />
          </button>
        {/each}
        <button class="icon-button" aria-label="More" aria-haspopup="menu" onclick={openMenu}><Ellipsis size={20} /></button>
      </div>
      <button
        class="circle"
        aria-label="Lyrics"
        aria-pressed={drawer.open === 'lyrics'}
        onclick={() => toggleDrawer('lyrics')}
      >
        <Quote size={20} />
      </button>
    </div>
  </div>

  {#if drawer.open}
    <section class="drawer" aria-label={drawer.open === 'queue' ? 'Queue' : 'Lyrics'}>
      {#if drawer.open === 'queue'}
        <Queue />
      {:else}
        {#key exact.id}<Lyrics trackID={exact.id} />{/key}
      {/if}
    </section>
  {/if}
</div>

<style>
  .now-playing {
    --ink: #fff;
    --dim: #ffffffdb;
    --line: #ffffff24;
    --fill: #ffffff1a;
    --fill-strong: #ffffff2e;
    --accent-text: #fff;
    --accent-fill: #fff;
    --on-accent: #1d1d1f;
    --focus-ring: #fff;
    --range-fill: #fff;
    --range-rest: #ffffff52;
    --popover: #3a3a3e;
    --collection-inset: 60px 24px;
    --margin: clamp(28px, 8.5vw, 72px);
    --pane: clamp(340px, 44vw, 616px);
    --column: min(100%, 520px);
    position: fixed;
    z-index: 40;
    inset: 0;
    display: grid;
    grid-template: 'cover' minmax(0, 1fr) 'titles' auto 'controls' auto / minmax(0, 1fr);
    justify-items: center;
    padding: calc(56px + env(safe-area-inset-top)) var(--margin) calc(24px + env(safe-area-inset-bottom));
    overflow: hidden;
    background: #1c1c1e;
    color: var(--ink);
    color-scheme: dark;
  }

  .now-playing:focus {
    outline: none;
  }

  .backdrop {
    position: absolute;
    inset: -90px;
    background: #1c1c1e;
  }

  .backdrop img {
    width: 100%;
    height: 100%;
    object-fit: cover;
    filter: blur(60px) saturate(1.25) brightness(0.36);
  }

  .close {
    position: absolute;
    z-index: 2;
    top: calc(12px + env(safe-area-inset-top));
    left: 14px;
    width: 44px;
    height: 44px;
    background: var(--fill);
  }

  .cover {
    position: relative;
    grid-area: cover;
    display: grid;
    place-items: center;
    width: var(--column);
    height: 100%;
    container-type: size;
  }

  .art {
    --artwork-radius: 18px;
    width: min(100cqw, 100cqh - 24px, 520px);
    border-radius: 18px;
    box-shadow:
      0 18px 40px #00000073,
      0 3px 6px #00000040;
    transition:
      transform 0.5s var(--ease-out),
      box-shadow 0.5s var(--ease-out);
  }

  .art.resting {
    box-shadow: 0 4px 12px #00000059;
    transform: scale(0.86);
  }

  .titles {
    position: relative;
    grid-area: titles;
    width: var(--column);
    padding: 10px 0;
    view-transition-name: now-playing-titles;
  }

  .album,
  .artist {
    color: var(--dim);
  }

  h2 {
    font-size: 1.375rem;
    letter-spacing: -0.01em;
  }

  .artist {
    font-size: 1.0625rem;
  }

  .titles a:hover {
    text-decoration: underline;
    text-underline-offset: 3px;
  }

  .controls {
    position: relative;
    z-index: 1;
    grid-area: controls;
    width: var(--column);
    view-transition-name: now-playing-controls;
  }

  .problem {
    min-height: 1.35em;
    text-align: center;
  }

  .transport,
  .bar {
    display: flex;
    align-items: center;
    justify-content: space-between;
  }

  .bar {
    margin-top: 14px;
    container-type: inline-size;
  }

  .skip,
  .play,
  .circle {
    display: grid;
    place-items: center;
    min-width: 48px;
    height: 56px;
    border-radius: 28px;
  }

  .skip,
  .play,
  .circle,
  .mode {
    transition: transform 0.2s var(--ease-out);
  }

  .skip:active,
  .play:active,
  .circle:active,
  .mode:active {
    transform: scale(0.88);
  }

  .mode {
    width: 44px;
    height: 44px;
    margin-inline: -10px;
  }

  .mode[aria-pressed='true'] {
    background: var(--fill-strong);
  }

  .circle {
    width: 48px;
    height: 48px;
    background: var(--fill);
  }

  .circle[aria-pressed='true'] {
    background: #fff;
    color: #1d1d1f;
  }

  .capsule {
    display: flex;
    align-items: center;
    height: 48px;
    padding: 0 8px;
    border-radius: 24px;
    background: var(--fill);
  }

  .capsule :global(.icon-button) {
    width: 44px;
    height: 44px;
  }

  @container (width < 304px) {
    .capsule > button:nth-child(4):not(:last-child) { display: none; }
  }

  @media (hover: hover), (pointer: fine) {
    @container (width < 348px) {
      .capsule > button:nth-child(4):not(:last-child) { display: none; }
    }

    @container (width < 304px) {
      .capsule > button:nth-child(3):not(:last-child) { display: none; }
    }
  }

  .drawer {
    position: relative;
    grid-area: drawer;
    display: flex;
    flex-direction: column;
    width: 100%;
    min-height: 0;
    overflow: hidden;
    scrollbar-color: #ffffff52 transparent;
    view-transition-name: now-playing-drawer;
  }

  .with-drawer {
    grid-template:
      'cover titles' auto
      'drawer drawer' minmax(0, 1fr)
      'controls controls' auto / 56px minmax(0, 1fr);
    column-gap: 12px;
    row-gap: 10px;
  }

  @media (max-width: 767px) {
    .with-drawer {
      padding-top: calc(66px + env(safe-area-inset-top));
    }

    .drawer {
      padding-bottom: 24px;
      mask-image: linear-gradient(to top, transparent, #000 28px);
    }
  }

  .with-drawer .cover {
    width: 56px;
    height: 56px;
  }

  .with-drawer .art {
    --artwork-radius: 8px;
    width: 56px;
    border-radius: 8px;
  }

  .with-drawer .titles {
    align-self: center;
    justify-self: start;
    padding: 0;
  }

  .with-drawer .album {
    display: none;
  }

  .with-drawer h2 {
    font-size: 1.0625rem;
  }

  .with-drawer .artist {
    font-size: 0.9375rem;
  }

  @media (min-width: 768px) {
    .now-playing {
      --margin: 48px;
    }

    .now-playing:not(.with-drawer) > :is(.cover, .titles, .controls) {
      max-width: calc(var(--pane) - 2 * var(--margin));
    }

    .with-drawer {
      grid-template:
        'cover drawer' minmax(0, 1fr)
        'titles drawer' auto
        'controls drawer' auto / calc(var(--pane) - 2 * var(--margin)) minmax(0, 1fr);
      row-gap: 0;
      column-gap: var(--margin);
      padding-right: 0;
    }

    .with-drawer .cover {
      width: 100%;
      height: 100%;
    }

    .with-drawer .art {
      --artwork-radius: 18px;
      width: min(100cqw, 100cqh - 24px, 520px);
      border-radius: 18px;
    }

    .with-drawer .titles {
      align-self: auto;
      width: 100%;
      padding: 10px 0;
    }

    .with-drawer .album {
      display: block;
    }

    .with-drawer h2 {
      font-size: 1.375rem;
    }

    .with-drawer .artist {
      font-size: 1.0625rem;
    }

    .drawer {
      width: calc(100% - 16px);
      height: calc(100% + 56px);
      margin: -40px 16px 0 0;
      padding: 16px;
      border-radius: 20px;
      background: #ffffff12;
    }
  }

  @media (min-width: 768px) and (min-height: 521px) {
    .art {
      transform-origin: bottom;
    }
  }

  @media (max-height: 520px) and (min-width: 600px) {
    .now-playing {
      grid-template:
        'cover titles' 1fr
        'cover controls' auto / minmax(0, 0.7fr) minmax(0, 1fr);
      gap: 0 32px;
      padding-block: 16px;
    }

    .titles,
    .with-drawer .titles {
      align-self: end;
      padding-top: 44px;
    }

    .with-drawer {
      grid-template:
        'titles drawer' 1fr
        'controls drawer' auto / minmax(0, 1fr) minmax(0, 1fr);
      padding-right: 16px;
    }

    .with-drawer .cover {
      display: none;
    }

    .drawer {
      height: 100%;
      margin: 0;
    }
  }
</style>
