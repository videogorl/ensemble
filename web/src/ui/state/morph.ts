import { tick } from 'svelte'

export function morph(change: () => void) {
  if (!document.startViewTransition || matchMedia('(prefers-reduced-motion: reduce)').matches) return change()
  const transition = document.startViewTransition(async () => {
    change()
    await tick()
  })
  transition.ready.catch(() => {})
}
