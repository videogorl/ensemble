<script lang="ts">
  import ArrowDownRight from 'lucide-svelte/icons/arrow-down-right'
  import ArrowUpRight from 'lucide-svelte/icons/arrow-up-right'
  import type { InsightCard } from '../../lib/contract'
  import InsightChart from './InsightChart.svelte'
  import InsightRows from './InsightRows.svelte'

  let { card, href }: { card: InsightCard; href: string } = $props()
</script>

<a {href}>
  <span class="label">{card.label}</span>
  <span class="headline">
    {#if card.trend === 'up'}<ArrowUpRight size={15} aria-hidden="true" />{:else if card.trend === 'down'}<ArrowDownRight size={15} aria-hidden="true" />{/if}
    {card.headline}
  </span>
  {#if card.compactRows}
    <InsightRows rows={card.rows.slice(0, card.compactRows)} linked={false} />
  {:else}
    <InsightChart chart={card.chart} compact />
  {/if}
</a>

<style>
  a { display: grid; grid-template-columns: minmax(0, 1fr); align-content: start; gap: 10px; padding: 16px; border-radius: 14px; background: var(--fill); border: 1px solid var(--line); min-width: 0; }
  .label { color: var(--accent-text); font-weight: 600; }
  .headline { font-weight: 600; font-size: var(--text-large); }
  .headline :global(svg) { display: inline; vertical-align: -2px; color: var(--dim); }
</style>
