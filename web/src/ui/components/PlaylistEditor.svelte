<script lang="ts">
  import { untrack } from 'svelte'
  import { useApp } from '../state/app.svelte'
  import type { Overlays } from '../state/overlays.svelte'
  import { count } from '../state/format'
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
      ...(destinations.value ?? []).map(server => ({
        key: server.key,
        label: request.trackIDs.length
          ? `${server.label} · ${server.trackIDs.length} of ${count(request.trackIDs.length, 'song')}` : server.label,
      })),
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
      const { accountKey } = app.cloud
      if (request.kind === 'create') {
        if (destination === 'shared') {
          const id = await cloud.createSharedPlaylist(title)
          const tracks = request.trackIDs
          close()
          app.router.go(paths.playlist(id))
          if (tracks.length && await app.attempt(
            cloud.addToSharedPlaylist(id, tracks),
            error => error instanceof Error ? error.message : 'Playlist created. iCloud couldn’t add those songs.',
          )) app.recentPlaylists.remember(accountKey, id)
          return
        }
        const targets = destination === '*' ? destinations.value?.map(server => server.key) ?? [] : [destination!]
        const created = await Promise.allSettled(targets.map(serverKey =>
          library.createPlaylist({ title, serverKey, trackIDs: request.kind === 'create' ? request.trackIDs : [] })))
        const successes = created.flatMap((result, index) => result.status === 'fulfilled'
          ? [{ ...result.value, key: targets[index] }] : [])
        if (!successes.length) {
          const failed = created[0]
          throw failed?.status === 'rejected' ? failed.reason : new Error('No compatible Plex server is available.')
        }
        for (const result of successes) app.recentPlaylists.remember(accountKey, result.id, result.key)
        close()
        app.router.go(paths.playlist(successes[0].id))
        const skipped = successes.filter(result => result.skipped).map(result => {
          const label = destinations.value?.find(server => server.key === result.key)?.label ?? result.key
          return `${label}: ${count(result.skipped, 'song')} skipped.`
        })
        if (successes.length < targets.length) skipped.push('Some servers did not confirm creation. Check their playlists before retrying.')
        if (skipped.length) app.overlays.show(skipped.join(' '))
      } else {
        if (shared) {
          await cloud.editSharedPlaylist(request.playlist.id, request.kind === 'rename'
            ? { kind: 'rename', title } : { kind: request.kind })
        } else {
          await library.editPlaylist(destination!, request.kind === 'delete' ? { kind: 'delete' } : { kind: 'rename', title })
        }
        const remaining = shared ? undefined : deleting ? copies.find(copy => copy.id !== destination)?.id : destination
        const next = remaining ? paths.playlist(remaining) : deleting ? paths.playlists : undefined
        if (next && app.router.path === paths.playlist(request.playlist.id)) app.router.go(next)
        close()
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
    {#if request.kind === 'create' && destination === '*' && request.trackIDs.length}
      <ul>
        {#each destinations.value ?? [] as server (server.key)}
          <li>{server.label} · {server.trackIDs.length} of {count(request.trackIDs.length, 'song')}</li>
        {/each}
      </ul>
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
  select { width: 100%; }
  input {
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
