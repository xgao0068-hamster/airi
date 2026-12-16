const HTTP_URL = /^https?:\/\/[^\s/]+\S*$/i
const LOCALHOST = /^localhost(?::\d{1,5})?(?:[/?#]\S*)?$/i
const IPV4 = /^\d{1,3}(?:\.\d{1,3}){3}(?::\d{1,5})?(?:[/?#]\S*)?$/
const HOST = /^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?::\d{1,5})?(?:[/?#]\S*)?$/i

/**
 * Returns the URL to open when the query looks like an address, else `null`.
 *
 * @example
 * urlFromQuery('example.com/a')
 * // => 'https://example.com/a'
 */
export function urlFromQuery(query: string): string | null {
  const value = query.trim()
  if (!value || /\s/.test(value))
    return null
  if (HTTP_URL.test(value))
    return value
  if (LOCALHOST.test(value) || IPV4.test(value))
    return `http://${value}`
  return HOST.test(value) ? `https://${value}` : null
}

export function webSearchUrl(query: string): string {
  return `https://www.google.com/search?q=${encodeURIComponent(query)}`
}

/** A new chat at Claude with the text in the box. The browser sends nothing until the user does. */
export function claudeSearchUrl(query: string): string {
  return `https://claude.ai/new?q=${encodeURIComponent(query)}`
}
