<script lang="ts">
  import { untrack } from 'svelte'
  import { useApp } from '../state/app.svelte'
  import type { Overlays } from '../state/overlays.svelte'
  import { paths } from '../state/paths'
  import Dialog from './Dialog.svelte'

  let { request }: { request: NonNullable<Overlays['playlistEditor']> } = $props()
  const app = useApp()
  const creating = $derived(request.kind === 'create')
  const leaving = $derived(request.kind === 'leave')
  const deleting = $derived(leaving || request.kind === 'delete')
  const shared = $derived(request.kind !== 'create' && request.playlist.kind === 'shared')
  let title = $state(untrack(() => request.kind === 'create' ? request.title ?? '' : request.playlist.title))
  let selected = $state('')
  let saving = $state(false)
  let problem = $state('')
  const destinations = app.load(library =>
    library.playlistDestinations(request.kind === 'create' ? request.trackIDs : []))
  const copies = $derived(request.kind === 'create' ? [] : request.playlist.plexCopies?.filter(copy => copy.canEdit) ?? [])
  const options = $derived(request.kind === 'create'
    ? [
      ...(request.acrossSources && (destinations.value?.length ?? 0) > 1 ? [{ key: '*', label: 'All compatible servers' }] : []),
      ...(destinations.value ?? []),
      ...(app.cloud.phase === 'signedIn' ? [{ key: 'shared', label: 'Shared Playlist (iCloud)' }] : []),
    ]
    : copies.map(copy => ({
      key: copy.id, label: destinations.value?.find(server => server.key === copy.serverKey)?.label ?? copy.serverKey,
    })))
  const destination = $derived(selected || (request.kind === 'create' && request.serverKey) || options[0]?.key)
  const heading = $derived(creating ? 'New Playlist' : leaving ? 'Leave Playlist?' : deleting ? 'Delete Playlist?' : 'Rename Playlist')
  const close = () => (app.overlays.playlistEditor = undefined)

  async function save(event: SubmitEvent) {
    event.preventDefault()
    if (saving || (!shared && !destination) || (!deleting && !title.trim())) return
    saving = true
    problem = ''
    try {
      const { cloud, library } = app.services
      if (request.kind === 'create') {
        if (destination === 'shared') {
          const id = await cloud.createSharedPlaylist(title)
          const tracks = request.trackIDs
          close()
          app.router.closeNowPlaying()
          app.router.go(paths.playlist(id))
          if (tracks.length) await app.attempt(
            cloud.addToSharedPlaylist(id, tracks),
            error => error instanceof Error ? error.message : 'Playlist created. iCloud couldn’t add those songs.',
          )
          return
        }
        const targets = destination === '*' ? destinations.value?.map(server => server.key) ?? [] : [destination!]
        const created = await Promise.allSettled(targets.map(serverKey =>
          library.createPlaylist({ title, serverKey, trackIDs: request.kind === 'create' ? request.trackIDs : [] })))
        const successes = created.flatMap(result => result.status === 'fulfilled' ? [result.value] : [])
        if (!successes.length) {
          const failed = created[0]
          throw failed?.status === 'rejected' ? failed.reason : new Error('No compatible Plex server is available.')
        }
        close()
        app.router.closeNowPlaying()
        app.router.go(paths.playlist(successes[0]))
        if (successes.length < targets.length) app.overlays.show('Playlist created on some servers. Refresh before retrying the others.')
      } else {
        if (shared) {
          await cloud.editSharedPlaylist(request.playlist.id, request.kind === 'rename'
            ? { kind: 'rename', title } : { kind: request.kind })
        } else {
          await library.editPlaylist(destination!, request.kind === 'delete' ? { kind: 'delete' } : { kind: 'rename', title })
        }
        close()
        if (app.router.path === paths.playlist(request.playlist.id)) {
          if (deleting && (shared || copies.length === 1)) app.router.go(paths.playlists)
          else if (!shared) {
            const remaining = deleting ? copies.find(copy => copy.id !== destination)?.id : destination
            if (remaining) app.router.go(paths.playlist(remaining))
          }
        }
      }
    } catch (error) {
      problem = error instanceof Error ? error.message : 'Couldn’t save the playlist. Try again.'
    } finally {
      saving = false
    }
  }
</script>

<Dialog title={heading} onclose={close}>
  <form onsubmit={save}>
    {#if request.kind === 'leave'}
      <p>Leave “{request.playlist.title}”? You’ll need an invitation to join again.</p>
    {:else if request.kind === 'delete'}
      <p>{shared ? `Delete “${request.playlist.title}” for everyone?` : `Delete “${request.playlist.title}” from its selected Plex server?`}</p>
    {:else}
      <label>Playlist name<input bind:value={title} required maxlength="255" /></label>
    {/if}
    {#if options.length}
      <label>{creating ? 'Create in' : 'Plex server'}
        <select value={destination} onchange={(event) => (selected = event.currentTarget.value)}>
          {#each options as option (option.key)}<option value={option.key}>{option.label}</option>{/each}
        </select>
      </label>
    {:else if !shared && destinations.loaded}
      <p class="dim">No compatible Plex server is available.</p>
    {/if}
    {#if problem}<p role="alert">{problem}</p>{/if}
    <footer>
      <button class="pill" type="button" onclick={close}>Cancel</button>
      <button class="pill primary" disabled={saving || (!shared && !destination) || (!deleting && !title.trim())}>
        {leaving ? 'Leave Playlist' : deleting ? 'Delete Playlist' : creating ? 'Create Playlist' : 'Save Name'}
      </button>
    </footer>
  </form>
</Dialog>

<style>
  form, label { display: grid; gap: 10px; }
  label { gap: 4px; font-weight: 600; }
  input, select {
    width: 100%;
    padding: 8px 10px;
    border: 1px solid var(--line);
    border-radius: 8px;
    background: var(--fill);
    color: var(--ink);
    font: inherit;
  }
  footer { display: flex; flex-wrap: wrap; justify-content: flex-end; gap: 8px; }
</style>
