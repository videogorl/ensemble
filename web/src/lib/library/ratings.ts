import type { ListQuery, MediaRating } from '../contract'

export const mediaRating = (row: { rating?: MediaRating; favorite: boolean }): MediaRating =>
  row.rating ?? (row.favorite ? 'favorite' : 'unrated')

export const ratingFilter = ({ rated, favoritesOnly }: ListQuery<string>) =>
  rated ?? (favoritesOnly ? 'favorite' : undefined)
