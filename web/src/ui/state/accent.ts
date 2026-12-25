import type { AccentColor } from '../../lib/contract'

type RGB = [number, number, number]

export const accents: { id: AccentColor; name: string; hex: string }[] = [
  { id: 'purple', name: 'Purple', hex: '#aa43b8' },
  { id: 'blue', name: 'Blue', hex: '#0478e2' },
  { id: 'pink', name: 'Pink', hex: '#ee2f5d' },
  { id: 'red', name: 'Red', hex: '#dc3e3d' },
  { id: 'orange', name: 'Orange', hex: '#ec6922' },
  { id: 'yellow', name: 'Yellow', hex: '#eabb02' },
  { id: 'green', name: 'Green', hex: '#20b54b' },
]

const readable = 4.6
const ink: RGB = [29, 29, 31]
const white: RGB = [255, 255, 255]
const black: RGB = [0, 0, 0]
const lightSidebar: RGB = [243, 243, 245]
const darkSidebar: RGB = [38, 38, 41]
const selectionStrength = 0.16

const parse = (hex: string) => [1, 3, 5].map((start) => parseInt(hex.slice(start, start + 2), 16)) as RGB
const mix = (from: RGB, to: RGB, amount: number) =>
  from.map((channel, index) => Math.round(channel + (to[index] - channel) * amount)) as RGB
const css = (color: RGB) => `rgb(${color.join(' ')})`

function luminance(color: RGB) {
  const [red, green, blue] = color.map((channel) => {
    const value = channel / 255
    return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4
  })
  return 0.2126 * red + 0.7152 * green + 0.0722 * blue
}

function contrast(a: RGB, b: RGB) {
  const [darker, lighter] = [luminance(a), luminance(b)].sort((x, y) => x - y)
  return (lighter + 0.05) / (darker + 0.05)
}

function shiftUntilReadable(color: RGB, toward: RGB, background: RGB) {
  let amount = 0
  while (amount < 1 && contrast(mix(color, toward, amount), background) < readable) amount += 0.02
  return mix(color, toward, amount)
}

export function accentVariables(accent: AccentColor) {
  const base = parse(accents.find(({ id }) => id === accent)!.hex)
  const inkOnAccent = contrast(base, ink) >= readable
  const fill = inkOnAccent ? base : shiftUntilReadable(base, black, white)
  const lightText = shiftUntilReadable(base, black, mix(lightSidebar, base, selectionStrength))
  const darkText = shiftUntilReadable(base, white, mix(darkSidebar, base, selectionStrength))
  return {
    '--accent': css(base),
    '--accent-fill': css(fill),
    '--on-accent': css(inkOnAccent ? ink : white),
    '--accent-text': `light-dark(${css(lightText)}, ${css(darkText)})`,
  }
}
