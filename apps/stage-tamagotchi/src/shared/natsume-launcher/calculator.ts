/**
 * Evaluates one arithmetic expression without `eval`.
 *
 * It supports `+ - × ÷ * / ^`, parentheses, decimals, thousands commas, and a trailing `%`.
 * It returns `null` for text that is not an expression with an operator.
 *
 * @example
 * calculate('2*(3+4)')
 * // => '14'
 */
export function calculate(input: string): string | null {
  const source = input
    // Chinese input methods give full-width commas and parentheses.
    .replace(/[,\uFF0C\s]/g, '')
    // Multiplication and division signs.
    .replace(/[\u00D7x]/gi, '*')
    .replace(/\u00F7/g, '/')
    .replace(/\uFF08/g, '(')
    .replace(/\uFF09/g, ')')
  if (!/^[\d.+\-*/^%()]+$/.test(source) || !/\d/.test(source) || !/[+\-*/^%]/.test(source.replace(/^-/, '')))
    return null

  let i = 0
  let failed = false
  const peek = () => source[i]

  function fail(): number {
    failed = true
    i = source.length
    return Number.NaN
  }

  function numberLiteral(): number {
    const found = /^(?:\d+(?:\.\d*)?|\.\d+)/.exec(source.slice(i))
    if (!found)
      return fail()
    i += found[0].length
    return Number.parseFloat(found[0])
  }

  function atom(): number {
    let value: number
    if (peek() === '(') {
      i++
      value = sum()
      if (peek() !== ')')
        return fail()
      i++
    }
    else if (peek() === '-') {
      i++
      return -atom()
    }
    else if (peek() === '+') {
      i++
      return atom()
    }
    else {
      value = numberLiteral()
    }
    while (peek() === '%') {
      i++
      value /= 100
    }
    return value
  }

  function power(): number {
    const base = atom()
    if (peek() !== '^')
      return base
    i++
    return base ** power()
  }

  function product(): number {
    let value = power()
    while (peek() === '*' || peek() === '/') {
      const operator = source[i++]
      const next = power()
      value = operator === '*' ? value * next : value / next
    }
    return value
  }

  function sum(): number {
    let value = product()
    while (peek() === '+' || peek() === '-') {
      const operator = source[i++]
      const next = product()
      value = operator === '+' ? value + next : value - next
    }
    return value
  }

  const result = sum()
  if (failed || i !== source.length || !Number.isFinite(result))
    return null
  return String(+result.toPrecision(12))
}
