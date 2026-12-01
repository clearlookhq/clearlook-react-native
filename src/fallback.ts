/**
 * Expo Go has no room for native code, so there Clearlook sends events from JavaScript: no crashes
 * or freezes, just events, kept in memory and sent every 30 seconds. Dev builds and release builds
 * use the native SDK.
 */
import { contactChannel } from './channel'

type Ev = Record<string, unknown>

function uuid4(): string {
  const h = '0123456789abcdef'
  let s = ''
  for (let i = 0; i < 32; i++) s += h[Math.floor(Math.random() * 16)]
  return `${s.slice(0, 8)}-${s.slice(8, 12)}-4${s.slice(13, 16)}-${'89ab'[Math.floor(Math.random() * 4)]}${s.slice(17, 20)}-${s.slice(20)}`
}

export class Fallback {
  private q: Ev[] = []
  private session = uuid4()
  private install = uuid4()
  private screen = ''
  private paused = false
  /** "react-native/1.0.0+android/js": the JavaScript-only sender, on Android or iOS */
  private get sdk() {
    return `${this.wrapper}+${this.platform}/js`
  }

  constructor(private key: string, private host: string, private app: string, private platform: string, private wrapper: string, private now = () => Date.now()) {}

  private build(name: string, props?: Record<string, unknown>): Ev {
    const t = this.now()
    return {
      event: name, ts: new Date(t).toISOString(), event_id: uuid4(), session_id: this.session, install_id: this.install,
      install_day: new Date(t).toISOString().slice(0, 10), platform: this.platform, sdk: this.sdk, os: this.platform,
      device_class: 'phone', screen: this.screen, debug: true, props: props || {},
    }
  }

  track(name: string, props?: Record<string, unknown>) {
    if (this.paused) return
    this.q.push(this.build(name, props))
    if (this.q.length > 1000) this.q.shift()
    if (this.q.length >= 50) void this.flush()
  }

  screenView(name: string) {
    if (!name || name === this.screen) return
    const previous = this.screen
    this.screen = name
    this.track('$screen', { name, previous })
  }

  contact(url: string) {
    const ch = contactChannel(url)
    if (ch) this.track('$contact', { channel: ch, screen: this.screen })
  }

  pending() {
    return this.q.length
  }

  async flush(): Promise<void> {
    if (this.q.length === 0 || this.paused) return
    const batch = this.q.splice(0, 50)
    try {
      const r = await fetch(this.host.replace(/\/$/, '') + '/api/mobile/v1/batch', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Clearlook-Key': this.key, 'X-Clearlook-App': this.app, 'X-Clearlook-Sdk': this.sdk },
        body: JSON.stringify({ sent_at: new Date(this.now()).toISOString(), events: batch }),
      })
      if (r.status === 401 || r.status === 403 || r.headers.get('X-Clearlook-Disable') === 'true') this.paused = true
      else if (r.status >= 500 || r.status === 429) this.q.unshift(...batch)
    } catch {
      this.q.unshift(...batch)
    }
  }
}
