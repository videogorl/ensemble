<script lang="ts">
  import type { InsightCard } from '../../lib/contract'
  import InsightCalendar from './InsightCalendar.svelte'
  import InsightChart from './InsightChart.svelte'
  import InsightRows from './InsightRows.svelte'

  let { card }: { card: InsightCard } = $props()
  const groupKinds = ['devices', 'genres', 'decades', 'sources']
  let picked = $state<string>()
  const grouped = $derived(groupKinds.includes(card.kind) && card.chart.type === 'shares' ? card.chart.shares : undefined)
  const group = $derived(grouped && (grouped.find(share => share.label === picked)
    ?? [...grouped].sort((a, b) => b.fraction - a.fraction)[0])?.label)
  const rows = $derived(group ? card.rows.filter(row => row.group === group) : card.rows)
  const showsNumber = $derived(!groupKinds.includes(card.kind)
    && !new RegExp(`(^|\\D)${card.number.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}(\\D|$)`).test(card.headline))
  const note = $derived.by(() => {
    if (!grouped || card.kind === 'sources') return
    return Number(card.number.replace(/\D/g, '')) > grouped.length
      ? `The bars show the top ${grouped.length} of ${card.number} ${card.caption}.`
      : `${card.number} ${card.caption} in all.`
  })
  const facts = $derived(card.facts.filter(fact => !(card.kind === 'listeningTime' && fact.includes('streak'))))
</script>

<article>
  {#if showsNumber}
    <p><strong>{card.number}</strong><span class="dim">{card.caption}</span></p>
  {/if}
  <h2>{card.headline}</h2>
  <InsightChart chart={card.chart} selected={group} onselect={grouped ? label => picked = label : undefined} />
  {#if note}<p class="dim">{note}</p>{/if}
  {#if card.calendar}
    <InsightCalendar calendar={card.calendar} noun={card.chart.type === 'bars' ? card.chart.noun : 'minute'} />
  {/if}
  {#if rows.length}<InsightRows {rows} />{/if}
  {#each facts as fact}<p class="dim">{fact}</p>{/each}
</article>

<style>
  article { display: grid; grid-template-columns: minmax(0, 1fr); gap: 16px; max-width: 760px; padding-block: 8px; }
  strong { display: block; color: var(--accent-text); font-size: clamp(2.5rem, 7vw, 3.5rem); line-height: 1.1; letter-spacing: -0.03em; }
  h2 { font-size: var(--text-large); text-wrap: pretty; }
</style>
