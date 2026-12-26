export interface Section {
  letter: string
  offset: number
}

function initial(text = '') {
  const key = text.replace(/^(the |an? )?["'()[\]]*/i, '').normalize('NFKD')
  const letter = key.charAt(0).toUpperCase()
  return /^[A-Z]$/.test(letter) ? letter : '#'
}

export function sections<Row>(rows: Row[], field: (row: Row) => string | undefined, reversed: boolean) {
  const grouped = Map.groupBy(rows, row => initial(field(row)))
  const letters = [...grouped.keys()].filter(letter => letter !== '#').sort()
  if (reversed) letters.reverse()
  if (grouped.has('#')) letters.push('#')
  let offset = 0
  const index = letters.map(letter => {
    const section = { letter, offset }
    offset += grouped.get(letter)!.length
    return section
  })
  return { rows: letters.flatMap(letter => grouped.get(letter)!), index }
}
