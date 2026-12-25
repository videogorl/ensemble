<script lang="ts">
  import { onMount } from 'svelte'
  import { CloudProbe, cloudUnavailable, openCloudKit } from './cloud'
  import type { AccentEdit, Playlist, PlaylistEdit } from './cloud'
  import { errorText, fetchLibrary, pollPin, redact, startPin } from './plex'
  import type { Playable, ServerResult } from './plex'
  import { play } from './playback'
  import type { Mode } from './playback'
  import { compareTitles, orderLibrary, runRules } from './rules'
  import type { AlbumRow, Library } from './rules'
  import { syntheticLibrary } from './sample'

  type Check = { status: 'not run' | 'pass' | 'fail'; detail: string; error?: string }
  const pending = (detail: string): Check => ({ status: 'not run', detail })
  const passed = (detail: string): Check => ({ status: 'pass', detail })
  const failed = (detail: string, error: unknown): Check => {
    const message = redact(errorText(error))
    const code = message.match(/\bHTTP [1-5]\d{2}\b/)?.[0]
    return { status: 'fail', detail: code ? `${detail} (${code})` : detail, error: message }
  }
  const ms = (value: number) => value.toFixed(1) + ' ms'

  let checks = $state({
    sample: pending('Run the 30,000-track check'),
    real: pending('Needs a Plex library'),
    plex: pending('Needs Plex sign-in'),
    albums: pending('Needs a Plex library'),
    direct: pending('Needs a Plex track'),
    hls: pending('Needs a Plex track'),
    settings: pending(cloudUnavailable || 'Needs iCloud sign-in'),
    change: pending(cloudUnavailable || 'Needs an explicit change'),
    restore: pending(cloudUnavailable || 'Needs an explicit restore'),
    join: pending(cloudUnavailable || 'Needs an invitation link'),
    zones: pending(cloudUnavailable || 'Needs iCloud sign-in'),
    add: pending(cloudUnavailable || 'Needs an explicit add'),
    remove: pending(cloudUnavailable || 'Needs an explicit remove'),
  })
  let plexBusy = $state(false)
  let mergeBusy = $state(false)
  let playbackBusy = $state(false)
  let cloudBusy = $state(false)
  let remoteOnly = $state(false)
  let authLink = $state('')
  let accountToken = $state('')
  let servers = $state<ServerResult[]>([])
  let song = $state<Playable>()
  let albumRows = $state<AlbumRow[]>([])
  let audio: HTMLAudioElement
  let cloud = $state<CloudProbe>()
  let cloudSDK = $state.raw<Awaited<ReturnType<typeof openCloudKit>>>()
  let accentEdit = $state<AccentEdit>()
  let playlists = $state<Playlist[]>([])
  let selection = $state(0)
  let shareLink = $state('')
  let itemEdit = $state<PlaylistEdit>()
  let copyStatus = $state('')

  onMount(() => {
    function preventAccidentalLeave(event: BeforeUnloadEvent) {
      if (accentEdit || itemEdit) {
        event.preventDefault()
        event.returnValue = true
      }
    }
    window.addEventListener('beforeunload', preventAccidentalLeave)
    return () => window.removeEventListener('beforeunload', preventAccidentalLeave)
  })

  function overall(...parts: Check[]) {
    if (parts.some(part => part.status === 'fail')) return 'fail'
    return parts.every(part => part.status === 'pass') ? 'pass' : 'not run'
  }

  async function mergeLibrary(data: Library, kind: 'sample' | 'real') {
    mergeBusy = true
    try {
      const input = orderLibrary(data)
      const run = await runRules(input)
      const { albums, trackIDs } = run.result
      if (!albums || !trackIDs || !data.tracks.length) throw new Error('No tracks to merge')
      checks[kind] = passed(
        `${input.tracks.length} → ${trackIDs.length} tracks, ${input.albums.length} → ${albums.length} albums. `
        + `First Wasm load ${ms(run.loadMs)} (${run.wasmBytes} bytes). `
        + `JS JSON transfer ${ms(run.transferMs)} (${run.inputBytes} in, ${run.outputBytes} out). `
        + `Swift merge ${ms(run.mergeMs)}, full Swift call ${ms(run.callMs)}.`,
      )
      if (kind === 'real') {
        const sortStart = performance.now()
        albumRows = albums.slice().sort((a, b) => compareTitles(a.title, b.title))
        checks.albums = passed(`${albums.length} album groups. Display sort ${ms(performance.now() - sortStart)}.`)
      }
    } catch (error) {
      checks[kind] = failed('Swift library batch', error)
      if (kind === 'real') checks.albums = pending('Needs a successful Swift batch')
    } finally {
      mergeBusy = false
    }
  }

  async function readPlex(signIn: boolean) {
    plexBusy = true
    servers = []
    albumRows = []
    song = undefined
    checks.direct = checks.hls = pending('Needs a Plex track')
    try {
      if (signIn) {
        const { pin, link } = await startPin()
        authLink = link
        checks.plex = pending('Approve the PIN on Plex, then return here')
        accountToken = await pollPin(pin)
        authLink = ''
      }
      checks.plex = pending('Paging Plex servers')
      const { library, results, song: first, ms: elapsed } = await fetchLibrary(accountToken, remoteOnly)
      servers = results
      song = first
      const complete = results.filter(server => !server.error).length
      const detail = `${complete}/${results.length} servers paged, ${library.albums.length} albums, ${library.tracks.length} tracks. ${ms(elapsed)}.`
      checks.plex = !results.length ? pending('Signed in. This account returned no Plex servers.')
        : complete === results.length ? passed(detail) : failed(detail, 'Some servers could not be paged')
      if (library.tracks.length) await mergeLibrary(library, 'real')
      else {
        checks.real = pending('Needs Plex tracks')
        checks.albums = pending('Needs Plex albums')
      }
    } catch (error) {
      checks.plex = failed('Plex sign-in or library read', error)
    } finally {
      authLink = ''
      plexBusy = false
    }
  }

  async function tryPlayback(mode: Mode) {
    if (!song) return
    playbackBusy = true
    checks[mode] = pending('Starting audio')
    try {
      const result = await play(audio, song, mode)
      checks[mode] = passed(`${result.engine} advanced the audio clock in ${ms(result.ms)}.`)
    } catch (error) {
      checks[mode] = failed('Audio playback', error)
    } finally {
      playbackBusy = false
    }
  }

  async function setupCloud() {
    cloudBusy = true
    try {
      cloudSDK ??= await openCloudKit()
      const sdk = cloudSDK
      function useIdentity(user: { userRecordName: string }) {
        cloud = new CloudProbe(sdk, user)
        checks.settings = pending('Signed in. Read EnsembleSettings.')
        checks.zones = pending('Signed in. List shared zones.')
        void sdk.whenUserSignsOut().then(() => {
          cloud = undefined
          playlists = []
          checks.settings = pending('Needs iCloud sign-in')
          checks.zones = pending('Needs iCloud sign-in')
          waitForSignIn()
        }).catch(cloudError)
      }
      function cloudError(error: unknown) {
        checks.settings = failed('iCloud sign-in', error)
        checks.zones = failed('iCloud sign-in', error)
      }
      function waitForSignIn() {
        void sdk.whenUserSignsIn().then(useIdentity).catch(cloudError)
      }
      const user = await sdk.setUpAuth()
      if (user) useIdentity(user)
      else {
        checks.settings = pending('Click Apple’s Sign In button')
        checks.zones = pending('Needs iCloud sign-in')
        waitForSignIn()
      }
    } catch (error) {
      checks.settings = failed('CloudKit JS setup', error)
      checks.zones = failed('CloudKit JS setup', error)
    } finally {
      cloudBusy = false
    }
  }

  async function cloudCheck(key: 'settings' | 'change' | 'restore' | 'join' | 'zones' | 'add' | 'remove',
    action: (client: CloudProbe) => Promise<string | Check>) {
    if (!cloud) return
    cloudBusy = true
    const start = performance.now()
    try {
      const result = await action(cloud)
      checks[key] = typeof result === 'string' ? passed(`${result} ${ms(performance.now() - start)}.`) : result
    } catch (error) {
      checks[key] = failed(`CloudKit operation after ${ms(performance.now() - start)}`, error)
    } finally {
      cloudBusy = false
    }
  }

  function readSettings() {
    return cloudCheck('settings', async client => {
      const result = await client.readSettings()
      return `Accent record and change tag read. HiddenMediaState.mutations: ${result.type}, ${result.bytes} bytes, ${result.count} decoded mutations.`
    })
  }

  function changeSetting() {
    checks.restore = pending('Restore the original accent color after the change')
    return cloudCheck('change', async client => {
      await client.changeAccent(edit => { accentEdit = edit })
      return 'Temporary accent color and new change tag confirmed.'
    })
  }

  function restoreSetting() {
    const edit = accentEdit
    if (!edit) return
    return cloudCheck('restore', async client => {
      await client.restoreAccent(edit)
      accentEdit = undefined
      return 'Original accent color confirmed.'
    })
  }

  function joinShared() {
    const link = shareLink.trim()
    shareLink = ''
    return cloudCheck('join', async client => {
      await client.joinPlaylist(link)
      return 'CloudKit accepted the invitation.'
    })
  }

  function listShared() {
    return cloudCheck('zones', async client => {
      const result = await client.listPlaylists()
      playlists = result.playlists
      selection = 0
      return `${result.zones} shared playlist zones, ${playlists.length} supported playlist roots.`
    })
  }

  function addItem() {
    const playlist = playlists[selection]
    const track = song
    if (!playlist || !track) return
    checks.remove = pending('Remove the probe item after the add')
    return cloudCheck('add', async client => {
      await client.addItem(playlist, track, edit => { itemEdit = edit })
      return 'Probe item added and read back.'
    })
  }

  function removeItem() {
    const edit = itemEdit
    if (!edit) return
    return cloudCheck('remove', async client => {
      await client.removeItem(edit)
      itemEdit = undefined
      return 'Probe item confirmed absent.'
    })
  }

  async function copyReport() {
    const safe = (label: string, check: Check) => `${label} — ${check.status}: ${check.detail}`
    const report = [
      'Ensemble browser probe',
      safe('1. Synthetic rules', checks.sample), safe('1. Real library rules', checks.real),
      safe('2. Plex sign-in and paging', checks.plex),
      ...servers.flatMap((server, index) => [
        `Server ${index + 1} — ${server.error ? 'fail' : 'pass'}: ${server.libraries} libraries, ${server.pages} pages, ${server.albums} albums, ${server.tracks} tracks`,
        ...server.routes.map(route => `  ${route.path} — ${route.error ? 'fail' : 'pass'}`),
      ]),
      safe('3. Merged albums', checks.albums),
      safe('4. Direct stream', checks.direct), safe('4. HLS stream', checks.hls),
      safe('5. Settings read', checks.settings), safe('5. Change', checks.change), safe('5. Restore', checks.restore),
      safe('6. Join', checks.join), safe('6. Shared zones', checks.zones), safe('6. Add', checks.add), safe('6. Remove', checks.remove),
    ].join('\n')
    try {
      await navigator.clipboard.writeText(redact(report))
      copyStatus = 'Report copied.'
    } catch (error) {
      copyStatus = redact(errorText(error))
    }
  }
</script>

{#snippet result(label: string, check: Check)}
  <p class="result"><strong>{label} — {check.status}</strong>: {check.detail}
    {#if check.error}<br><code>{check.error}</code>{/if}
  </p>
{/snippet}

<h1>Ensemble browser probe</h1>

<section>
  <h2>1. Swift rules and timings</h2>
  <button onclick={() => mergeLibrary(syntheticLibrary(), 'sample')} disabled={mergeBusy || plexBusy}>Merge 30,000 generated tracks</button>
  <div id="synthetic-result">{@render result('Synthetic library', checks.sample)}</div>
  {@render result('Real Plex library', checks.real)}
</section>

<section>
  <h2>2. Plex PIN, servers and paging</h2>
  <label><input type="checkbox" bind:checked={remoteOnly} disabled={plexBusy}> Use remote HTTPS routes only</label>
  <p>For the local test, allow Chrome’s local network prompt. To test fallback, deny it or select remote routes and reload the library.</p>
  <button onclick={() => readPlex(true)} disabled={plexBusy || playbackBusy || Boolean(accountToken)}>Start Plex PIN sign-in</button>
  <button onclick={() => readPlex(false)} disabled={plexBusy || playbackBusy || !accountToken}>Reload Plex library</button>
  {#if authLink}<p><a href={authLink} target="_blank" rel="noreferrer">Open Plex to approve this PIN</a></p>{/if}
  {@render result('Plex', checks.plex)}
  {#each servers as server}
    <p><strong>{redact(server.name)}</strong> · {server.libraries} libraries · {server.pages} pages · {server.albums} albums · {server.tracks} tracks</p>
    {#if server.error}<p>{server.error}</p>{/if}
    <ul>
      {#each server.routes as route}
        <li>{route.path} — {route.error || 'pass'}</li>
      {/each}
    </ul>
  {/each}
</section>

<section>
  <h2>3. Merged albums</h2>
  {@render result('Swift album groups', checks.albums)}
  {#if albumRows.length}
    <ol class="albums">
      {#each albumRows as album}
        <li>{album.title}{album.artist ? ' · ' + album.artist : ''} ({album.copies.length} {album.copies.length === 1 ? 'copy' : 'copies'})</li>
      {/each}
    </ol>
  {/if}
</section>

<section>
  <h2>4. Direct audio and HLS — {overall(checks.direct, checks.hls)}</h2>
  {#if song}<p>Track: {song.track.title}</p>{/if}
  <button onclick={() => tryPlayback('direct')} disabled={!song || plexBusy || playbackBusy}>Play direct file</button>
  <button onclick={() => tryPlayback('hls')} disabled={!song || plexBusy || playbackBusy}>Play HLS transcode</button>
  <p><audio controls preload="none" bind:this={audio}></audio></p>
  {@render result('Direct file', checks.direct)}
  {@render result('HLS', checks.hls)}
</section>

<section>
  <h2>5. iCloud settings — {overall(checks.settings, checks.change, checks.restore)}</h2>
  {#if !cloudUnavailable}
    {#if !cloud && (!cloudSDK || checks.settings.status === 'fail')}
      <button onclick={setupCloud} disabled={cloudBusy}>Load iCloud sign-in</button>
    {/if}
    <div id="apple-sign-in-button"></div>
    <div id="apple-sign-out-button"></div>
    <p>The test changes the accent color in the development container. Keep this tab open until you restore it.</p>
    <button onclick={readSettings} disabled={!cloud || cloudBusy}>Read EnsembleSettings</button>
    <button onclick={changeSetting} disabled={!cloud || cloudBusy || Boolean(accentEdit)}>Change accent color temporarily</button>
    <button onclick={restoreSetting} disabled={!cloud || cloudBusy || !accentEdit}>Restore original accent color</button>
    {#if accentEdit}<p>Original color: {accentEdit.original}. Restore it before closing the tab.</p>{/if}
  {/if}
  {@render result('Read settings', checks.settings)}
  {@render result('Change setting', checks.change)}
  {@render result('Restore setting', checks.restore)}
</section>

<section>
  <h2>6. Shared Playlist edits — {overall(checks.join, checks.zones, checks.add, checks.remove)}</h2>
  {#if !cloudUnavailable}
    <p><label>Invitation link <input type="password" autocomplete="off" bind:value={shareLink} disabled={!cloud || cloudBusy}></label>
      <button onclick={joinShared} disabled={!cloud || cloudBusy || !shareLink}>Join Shared Playlist</button></p>
    <button onclick={listShared} disabled={!cloud || cloudBusy}>List shared playlist zones</button>
    {#if playlists.length}
      <p><label>Playlist <select bind:value={selection} disabled={cloudBusy || Boolean(itemEdit)}>
        {#each playlists as playlist, index}
          <option value={index}>{playlist.title}</option>
        {/each}
      </select></label></p>
    {/if}
    <p>Choose a disposable playlist shared with edit access. Add uses the Plex test track. Remove deletes only the item added by this tab.</p>
    <button onclick={addItem} disabled={!cloud || cloudBusy || !song || !playlists.length || Boolean(itemEdit)}>Add one Plex track to selected Shared Playlist</button>
    <button onclick={removeItem} disabled={!cloud || cloudBusy || !itemEdit}>Remove the added track and restore the playlist</button>
  {/if}
  {@render result('Join Shared Playlist', checks.join)}
  {@render result('List shared zones', checks.zones)}
  {@render result('Add probe item', checks.add)}
  {@render result('Remove probe item', checks.remove)}
</section>

<button onclick={copyReport}>Copy report</button>
<span role="status">{copyStatus}</span>

<style>
  section { margin-block: 1.5rem; }
  .albums { max-height: 24rem; overflow: auto; }
  code { overflow-wrap: anywhere; }
</style>
