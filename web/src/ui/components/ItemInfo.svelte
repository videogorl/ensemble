<script lang="ts">
  import type { CopyInfo, InfoRequest } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { clock } from '../state/format'
  import Artwork from './Artwork.svelte'
  import Dialog from './Dialog.svelte'
  import MediaFacts from './MediaFacts.svelte'

  let { request }: { request: InfoRequest } = $props()
  const app = useApp()
  const opener = document.activeElement instanceof HTMLElement ? document.activeElement : undefined

  function close() {
    app.overlays.itemInfo = undefined
    const target = opener?.isConnected ? opener : document.querySelector<HTMLElement>('main h1')
    target?.focus({ preventScroll: true })
  }

  const lyrics = app.load(library => request.kind === 'track' ? library.lyrics(request.id) : Promise.resolve([]))
  const lyricText = $derived(lyrics.value?.map(line => line.text).join('\n'))
  const copies = app.load(library => library.info(request.kind, request.id))
  const kindName = { track: 'Song', album: 'Album', artist: 'Artist', playlist: 'Playlist' }
  const dates = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium' })
  const number = new Intl.NumberFormat(undefined, { maximumFractionDigits: 1 })
  const knownCodecs: Record<string, string> = { pcm: 'WAV', opus: 'Opus', vorbis: 'Vorbis' }

  function date(seconds?: number) {
    const date = new Date((seconds ?? NaN) * 1000)
    return Number.isFinite(date.getTime()) ? dates.format(date) : undefined
  }

  function size(bytes?: number) {
    if (!bytes) return
    if (bytes >= 1e9) return `${number.format(bytes / 1e9)} GB`
    if (bytes >= 1e6) return `${number.format(bytes / 1e6)} MB`
    if (bytes >= 1e3) return `${number.format(bytes / 1e3)} KB`
    return `${bytes} bytes`
  }

  function fields(copy: CopyInfo): [string, string | number | undefined][] {
    const track = [copy.trackNumber, copy.discNumber && copy.discNumber > 1 ? `Disc ${copy.discNumber}` : undefined]
      .filter(Boolean).join(' · ')
    return [
      ['Server', copy.server], ['Library', copy.library], ['Account', copy.account],
      ['Artist', copy.artist], ['Album', copy.album], ['Year', copy.year], ['Track', track],
      ['Tracks', copy.trackCount], ['Albums', copy.albumCount],
      ['Duration', copy.durationSeconds ? clock(copy.durationSeconds) : undefined],
      ['Plays', copy.playCount], ['Added', date(copy.addedAt)], ['Modified', date(copy.modifiedAt)],
      ['Last Played', date(copy.lastPlayedAt)],
    ]
  }
</script>

<Dialog title="Get Info" onclose={close}>
  <div class="content">
    <div class="item">
      <div class="cover"><Artwork artwork={request.artwork} size={64} round={request.kind === 'artist'} /></div>
      <div><h3>{request.title}</h3><p class="dim">{kindName[request.kind]}</p></div>
    </div>
    {#if request.kind === 'track'}
      <details>
        <summary>Lyrics</summary>
        {#if lyricText}
          <p class="lyrics">{lyricText}</p>
        {:else}
          <p class="dim" role="status">{lyrics.failed ? 'Lyrics didn’t load.' : lyrics.loaded ? 'No lyrics for this song.' : 'Loading lyrics…'}</p>
          {#if lyrics.failed}<button class="text-button" onclick={lyrics.retry}>Retry</button>{/if}
        {/if}
      </details>
    {/if}
    {#if copies.value?.length}
      {#each copies.value as copy (copy.id)}
        <section>
          <h4>{[copy.library ?? 'Library Details', copy.server].filter(Boolean).join(' · ')}</h4>
          <MediaFacts fields={fields(copy)} />
          {#if copy.file && Object.values(copy.file).some(Boolean)}
            {const file = $derived(copy.file)}
            <h4 class="file">File</h4>
            <MediaFacts fields={[
              ['Format', file.codec && (knownCodecs[file.codec.toLowerCase()] ?? file.codec.toUpperCase())],
              ['Bitrate', file.bitrate ? `${number.format(file.bitrate)} kbps` : undefined],
              ['Sample Rate', file.sampleRate ? `${number.format(file.sampleRate / 1000)} kHz` : undefined],
              ['Bit Depth', file.bitDepth ? `${file.bitDepth}-bit` : undefined],
              ['Channels', file.channels], ['Size', size(file.size)], ['Path', file.path],
            ]} />
          {/if}
        </section>
      {/each}
    {:else}
      <p class="dim" role="status">{copies.failed || copies.loaded ? 'Details aren’t available.' : 'Loading details…'}</p>
    {/if}
  </div>
</Dialog>

<style>
  .content {
    overflow: auto;
    block-size: min(520px, calc(100dvh - 90px));
    min-block-size: 0;
    scrollbar-width: thin;
  }

  .item {
    display: flex;
    gap: 12px;
    align-items: center;
    margin-block-end: 16px;
  }

  .item h3 { overflow-wrap: anywhere; }

  .cover {
    flex: none;
    width: 64px;
  }

  section {
    border-block-start: 1px solid var(--line);
    padding-block: 12px;
  }

  details {
    border-block-start: 1px solid var(--line);
    padding-block: 12px;
  }

  summary {
    font-weight: 600;
    cursor: pointer;
  }

  .lyrics {
    margin-block-start: 8px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }

  h4 { margin-block-end: 8px; }
  .file { margin-block-start: 12px; }
</style>
