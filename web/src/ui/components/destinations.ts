import Disc from 'lucide-svelte/icons/disc-3'
import Ellipsis from 'lucide-svelte/icons/ellipsis'
import EyeOff from 'lucide-svelte/icons/eye-off'
import Guitar from 'lucide-svelte/icons/guitar'
import Heart from 'lucide-svelte/icons/heart'
import ListMusic from 'lucide-svelte/icons/list-music'
import MicVocal from 'lucide-svelte/icons/mic-vocal'
import Music from 'lucide-svelte/icons/music'
import Search from 'lucide-svelte/icons/search'
import Settings from 'lucide-svelte/icons/settings'
import type { IconComponent } from '../state/overlays.svelte'
import { paths } from '../state/paths'

export interface Destination {
  href: string
  title: string
  icon: IconComponent
}

const destination = (href: string, title: string, icon: unknown): Destination => ({
  href,
  title,
  icon: icon as IconComponent,
})

const songs = destination(paths.songs, 'Songs', Music)
const artists = destination(paths.artists, 'Artists', MicVocal)
const albums = destination(paths.albums, 'Albums', Disc)
const genres = destination(paths.genres, 'Genres', Guitar)
const playlists = destination(paths.playlists, 'Playlists', ListMusic)
const favorites = destination(paths.favorites, 'Favorites', Heart)
const hidden = destination(paths.hidden, 'Hidden', EyeOff)

export const libraryDestinations = [songs, artists, albums, genres, playlists, favorites, hidden]
export const moreDestinations = [songs, genres, favorites, hidden, destination(paths.settings, 'Settings', Settings)]
export const tabDestinations = [
  artists,
  albums,
  playlists,
  destination(paths.search, 'Search', Search),
  destination(paths.more, 'More', Ellipsis),
]

export const isWithin = (path: string, href: string) => path === href || path.startsWith(`${href}/`)
