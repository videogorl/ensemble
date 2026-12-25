const two = (value: number) => String(value).padStart(2, '0')

export function clock(seconds: number) {
  const whole = Math.max(0, Math.floor(seconds))
  const hours = Math.floor(whole / 3600)
  const minutes = Math.floor((whole % 3600) / 60)
  return hours ? `${hours}:${two(minutes)}:${two(whole % 60)}` : `${minutes}:${two(whole % 60)}`
}

export function runningTime(seconds: number) {
  const minutes = Math.round(seconds / 60)
  const hours = Math.floor(minutes / 60)
  if (!hours) return `${minutes} min`
  return minutes % 60 ? `${hours} hr ${minutes % 60} min` : `${hours} hr`
}

export const count = (value: number, singular: string, plural = `${singular}s`) =>
  `${value.toLocaleString()} ${value === 1 ? singular : plural}`

export const totalSeconds = (tracks: { durationSeconds: number }[]) =>
  tracks.reduce((sum, track) => sum + track.durationSeconds, 0)
