import type { Action } from '../../lib/cloud/actions'
import type { InfoRequest, PlaylistRow } from '../../lib/contract'
import type { Icon } from 'lucide-svelte'

export type IconComponent = typeof Icon

export interface MenuItem {
  action?: Action
  label: string
  icon?: IconComponent
  checked?: boolean
  run(): void
}

export type MenuGroup = MenuItem[]

interface HeadedGroup {
  heading?: string
  items: MenuGroup
}

interface OpenMenu {
  title: string
  groups: HeadedGroup[]
  x: number
  y: number
  alignEnd: boolean
  returnFocus: HTMLElement | null
}

interface Toast {
  text: string
  action?: { label: string; run(): void }
}

const toastMilliseconds = 5_000

export class Overlays {
  menu = $state.raw<OpenMenu>()
  toast = $state.raw<Toast>()
  customizingActions = $state(false)
  itemInfo = $state.raw<InfoRequest>()
  announcement = $state('')
  addingSongs = $state.raw<PlaylistRow>()
  addingToPlaylist = $state.raw<{ title: string; trackIDs: () => Promise<string[]>; queue?: boolean; exclude?: string }>()
  playlistEditor = $state.raw<
    | { kind: 'create'; trackIDs: string[]; serverKey?: string; acrossSources?: boolean; title?: string }
    | { kind: 'rename' | 'delete' | 'leave'; playlist: PlaylistRow }
  >()
  #toastTimer?: ReturnType<typeof setTimeout>

  openMenu(event: MouseEvent, title: string, groups: (MenuGroup | HeadedGroup)[]) {
    event.preventDefault()
    event.stopPropagation()
    const origin = event.currentTarget as HTMLElement
    const fromButton = event.type === 'click'
    const fromKeyboard = !fromButton && event.clientX === 0 && event.clientY === 0
    const box = origin.getBoundingClientRect()
    this.menu = {
      title,
      groups: groups
        .map((group) => (Array.isArray(group) ? { items: group } : group))
        .filter(({ items }) => items.length > 0),
      x: fromButton ? box.right : fromKeyboard ? box.left + 48 : event.clientX,
      y: fromButton || fromKeyboard ? box.bottom : event.clientY,
      alignEnd: fromButton,
      returnFocus: fromButton ? origin : (document.activeElement as HTMLElement | null),
    }
  }

  closeMenu({ restoreFocus = true } = {}) {
    const target = this.menu?.returnFocus
    this.menu = undefined
    if (restoreFocus) target?.focus({ preventScroll: true })
  }

  show(text: string, action?: Toast['action']) {
    clearTimeout(this.#toastTimer)
    this.toast = { text, action }
    this.#toastTimer = setTimeout(() => this.dismissToast(), toastMilliseconds)
  }

  dismissToast() {
    clearTimeout(this.#toastTimer)
    this.toast = undefined
  }
}
