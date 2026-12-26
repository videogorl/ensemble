export type Drawer = 'queue' | 'lyrics'

export const drawer = $state<{ open: Drawer | undefined }>({ open: undefined })
