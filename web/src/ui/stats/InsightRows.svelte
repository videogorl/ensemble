<script lang="ts">
  import ChevronRight from 'lucide-svelte/icons/chevron-right'
  import Play from 'lucide-svelte/icons/play'
  import type { InsightRow } from '../../lib/contract'
  import Artwork from '../components/Artwork.svelte'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'

  let { rows, linked = true }: { rows: InsightRow[]; linked?: boolean } = $props()
  const app = useApp()

  function href(row: InsightRow) {
    if (row.playlistID) return paths.playlist(row.playlistID)
    if (row.item?.kind === 'album') return paths.album(row.item.row.id)
    if (row.item?.kind === 'artist') return paths.artist(row.item.row.id)
  }
</script>

<ul role="list">
  {#each rows as row, index (index)}
    {const link = $derived(linked ? href(row) : undefined)}
    {const track = $derived(linked && row.item?.kind === 'track' && !row.item.row.unplayableReason ? row.item.row : undefined)}
    <li>
      {#if row.section}<h3>{row.section}</h3>{/if}
      {#snippet label()}
        {#if row.kind}
          <span class="art"><Artwork artwork={row.item?.row.artwork} size={40} round={row.kind === 'artists'} /></span>
        {/if}
        <span class="description">
          <span class="truncate title">{row.title}</span>
          {#if row.subtitle}<span class="dim">{row.subtitle}</span>{/if}
        </span>
        <span class="dim detail">{row.detail}</span>
      {/snippet}
      {#if link}
        <a class="row" href={link}>{@render label()}<ChevronRight size={14} /></a>
      {:else if track}
        <button class="row" onclick={() => app.play([track])} aria-label={`Play ${row.title}, ${row.detail}`}>
          {@render label()}<Play size={14} />
        </button>
      {:else}
        <span class="row">{@render label()}</span>
      {/if}
    </li>
  {/each}
</ul>

<style>
  ul { display: grid; gap: 4px; padding: 0; list-style: none; }
  h3 { font-size: var(--text-large); padding-block: 14px 4px; }
  li:first-child h3 { padding-block-start: 0; }
  .row { display: flex; align-items: center; gap: 10px; width: 100%; min-height: var(--control); text-align: start; }
  .art { width: 40px; flex: none; }
  .description { display: grid; flex: 1; min-width: 0; }
  .description .dim, .detail { font-size: var(--text-caption); }
  .title { font-weight: 600; }
  .detail { text-align: end; max-width: 50%; }
</style>
