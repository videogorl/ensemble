const scenarios = ['ready', 'signedOut', 'loading', 'failed', 'empty', 'broken', 'slow'] as const
export type Scenario = (typeof scenarios)[number]

const storageKey = 'ensemble.sample'

export function currentScenario(): Scenario {
  const requested = new URLSearchParams(location.search).get('sample') ?? sessionStorage.getItem(storageKey)
  const scenario = scenarios.find((name) => name === requested) ?? 'ready'
  sessionStorage.setItem(storageKey, scenario)
  return scenario
}
