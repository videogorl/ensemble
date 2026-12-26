<script lang="ts">
  import type { Services } from './lib/contract'
  import AddSongsDialog from './ui/components/AddSongsDialog.svelte'
  import ItemInfo from './ui/components/ItemInfo.svelte'
  import MenuHost from './ui/components/MenuHost.svelte'
  import NowPlayingActions from './ui/components/NowPlayingActions.svelte'
  import PlaylistEditor from './ui/components/PlaylistEditor.svelte'
  import PlaylistPicker from './ui/components/PlaylistPicker.svelte'
  import Shell from './ui/components/Shell.svelte'
  import ToastHost from './ui/components/ToastHost.svelte'
  import Page from './ui/pages/Page.svelte'
  import NowPlaying from './ui/player/NowPlaying.svelte'
  import Shortcuts from './ui/Shortcuts.svelte'
  import { accentVariables } from './ui/state/accent'
  import { provideApp } from './ui/state/app.svelte'
  import './ui/global.css'

  let { services }: { services: Services } = $props()
  const app = provideApp(() => services)
  const { router } = app
  const track = $derived(app.currentTrack)
  const nowPlaying = $derived(track && [track.title, track.artist].filter(Boolean).join(' by '))

  $effect(() => {
    if (router.nowPlayingOpen && !track) router.closeNowPlaying()
  })

  $effect(() => {
    for (const [name, value] of Object.entries(accentVariables(app.cloud.accent))) {
      document.documentElement.style.setProperty(name, value)
    }
  })
</script>

<svelte:window onpopstate={router.handlePopState} onpagehide={router.handlePageHide} />
<svelte:document onclick={router.followLink} />

<Shortcuts />
<Shell><Page /></Shell>
{#if app.nowPlayingVisible && track}<NowPlaying {track} />{/if}
{#if !app.signedOut && app.overlays.addingSongs}
  <AddSongsDialog playlist={app.overlays.addingSongs} onclose={() => (app.overlays.addingSongs = undefined)} />
{/if}
{#if app.overlays.addingToPlaylist}<PlaylistPicker />{/if}
{#if app.overlays.playlistEditor}<PlaylistEditor request={app.overlays.playlistEditor} />{/if}
<MenuHost />
{#if !app.signedOut && app.overlays.customizingActions}<NowPlayingActions />{/if}
{#if !app.signedOut && app.overlays.itemInfo}
  {#key app.overlays.itemInfo}<ItemInfo request={app.overlays.itemInfo} />{/key}
{/if}
<ToastHost />
<div class="visually-hidden" aria-live="polite">{nowPlaying ? `Now playing ${nowPlaying}` : ''}</div>
<div class="visually-hidden" aria-live="polite">{app.overlays.announcement}</div>
