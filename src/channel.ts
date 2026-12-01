/** Contact link → channel, the same rule as the native SDKs; the number or address is never sent. */
export function contactChannel(url: string): string | null {
  const u = url.trim().toLowerCase()
  const scheme = u.split(':')[0]
  const host = (u.split('://')[1] || '').split(/[/?#]/)[0].replace(/^www\./, '')
  const web = scheme === 'https' || scheme === 'http'
  if (scheme === 'whatsapp' || (web && ['wa.me', 'api.whatsapp.com', 'chat.whatsapp.com'].includes(host))) return 'whatsapp'
  if (scheme === 'tel') return 'phone'
  if (scheme === 'sms' || scheme === 'smsto') return 'sms'
  if (scheme === 'mailto') return 'email'
  if (scheme === 'tg' || (web && (host === 't.me' || host === 'telegram.me'))) return 'telegram'
  if (scheme === 'fb-messenger' || (web && host === 'm.me')) return 'messenger'
  return null
}
