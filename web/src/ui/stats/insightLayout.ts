import type { InsightCard, InsightKind } from '../../lib/contract'
import { insightKinds } from '../../lib/library/statsInsights'
import { readStored, store } from '../state/stored'

const key = 'ensemble.stats.insightsLayout'

export interface InsightLayout { order: string[]; hidden: string[] }

const strings = (value: unknown) => Array.isArray(value) ? value.filter(name => typeof name === 'string') : []

export function readInsightLayout(): InsightLayout {
  const value = readStored<Partial<InsightLayout>>(key, {})
  return { order: strings(value.order), hidden: strings(value.hidden) }
}

export const saveInsightLayout = (layout: InsightLayout) => store(key, layout)

const fullOrder = ({ order }: InsightLayout) => [...new Set<string>([...order, ...insightKinds])]

export const orderedKinds = (layout: InsightLayout) =>
  fullOrder(layout).filter((name): name is InsightKind => insightKinds.includes(name as InsightKind))

export const arrangedCards = (layout: InsightLayout, cards: InsightCard[]) =>
  orderedKinds(layout).filter(kind => !layout.hidden.includes(kind))
    .flatMap(kind => cards.filter(card => card.kind === kind))

export function movedKind(layout: InsightLayout, kind: InsightKind, step: -1 | 1): InsightLayout {
  const known = orderedKinds(layout)
  const other = known[known.indexOf(kind) + step]
  if (!other) return layout
  return { ...layout, order: fullOrder(layout).map(name => name === kind ? other : name === other ? kind : name) }
}

export const shownKind = (layout: InsightLayout, kind: InsightKind, shown: boolean): InsightLayout => ({
  ...layout, hidden: shown ? layout.hidden.filter(name => name !== kind) : [...new Set([...layout.hidden, kind])],
})
