import ChartColumn from 'lucide-svelte/icons/chart-column'
import Disc from 'lucide-svelte/icons/disc-3'
import Ellipsis from 'lucide-svelte/icons/ellipsis'
import EyeOff from 'lucide-svelte/icons/eye-off'
import Guitar from 'lucide-svelte/icons/guitar'
import Heart from 'lucide-svelte/icons/heart'
import House from 'lucide-svelte/icons/house'
import ListMusic from 'lucide-svelte/icons/list-music'
import MicVocal from 'lucide-svelte/icons/mic-vocal'
import Music from 'lucide-svelte/icons/music'
import Search from 'lucide-svelte/icons/search'
import Settings from 'lucide-svelte/icons/settings'
import type { IconComponent } from '../state/overlays.svelte'
import { paths } from '../state/paths'

const destination = (href: string, title: string, icon: IconComponent) => ({ href, title, icon })

const home = destination(paths.home, 'Home', House)
const songs = destination(paths.songs, 'Songs', Music)
export const artists = destination(paths.artists, 'Artists', MicVocal)
const albums = destination(paths.albums, 'Albums', Disc)
export const genres = destination(paths.genres, 'Genres', Guitar)
export const playlists = destination(paths.playlists, 'Playlists', ListMusic)
const favorites = destination(paths.favorites, 'Favorites', Heart)
const stats = destination(paths.stats, 'Stats', ChartColumn)
const hidden = destination(paths.hidden, 'Hidden', EyeOff)

export const libraryDestinations = [home, songs, artists, albums, genres, favorites, stats, hidden]
export const moreDestinations = [songs, albums, genres, favorites, stats, hidden, destination(paths.settings, 'Settings', Settings)]
export const tabDestinations = [
  { ...home, title: 'Feed' },
  artists,
  playlists,
  destination(paths.search, 'Search', Search),
  destination(paths.more, 'More', Ellipsis),
]

export const isWithin = (path: string, href: string) => path === href || path.startsWith(`${href}/`)
