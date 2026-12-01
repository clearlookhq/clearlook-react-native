/**
 * Clearlook for React Native and Expo: who uses your app, where it breaks, and who taps to contact you.
 *
 *   import { Clearlook, useClearlookNavigation } from '@clearlookhq/react-native'
 *   Clearlook.init('pk_live_...')
 *   const nav = useNavigationContainerRef(); useClearlookNavigation(nav)
 *
 * In dev and release builds the native SDKs (Android, iOS) do the work: crashes, freezes, the disk
 * queue. In Expo Go, which can't load native code, events still go from JavaScript.
 */
import { NativeModules, Platform } from 'react-native'
import { Fallback } from './fallback'
import { parseStack } from './stack'

export { parseStack } from './stack'
export { contactChannel } from './channel'

export const VERSION = '0.0.1'
const WRAPPER = `react-native/${VERSION}`

export type ClearlookOptions = {
  /** your own server when you self-host */
  host?: string
  crashes?: boolean
  contactTaps?: boolean
  kidsMode?: boolean
  flushIntervalSec?: number
  /** null: debug builds count as debug */
  debug?: boolean
  /** iOS: a hang is the main thread blocked this long */
  hangThresholdMs?: number
  /** Expo Go only: the app id to send as (the key only works from the apps you allow) */
  appId?: string
}

type Native = Record<string, (...a: any[]) => any>
const native = (): Native | undefined => NativeModules.Clearlook as Native | undefined

let started = false
let fallback: Fallback | null = null

function call(method: string, ...args: unknown[]) {
  try {
    const n = native()
    if (n && typeof n[method] === 'function') n[method](...args)
  } catch (e) {
    if (typeof __DEV__ !== 'undefined' && __DEV__) console.warn(`Clearlook: ${method} ignored`, e)
  }
}

function reportError(e: unknown, fatal: boolean, props?: Record<string, unknown>) {
  try {
    const err = e instanceof Error ? e : new Error(String(e))
    if (fallback) return // Expo Go: crash reports need the native SDK
    call('captureError', { type: 'js', exceptionType: err.name || 'Error', message: err.message || String(e), frames: parseStack(err.stack), fatal, props: props ?? null })
  } catch {}
}

function hookErrors() {
  if (typeof ErrorUtils !== 'undefined' && ErrorUtils) {
    const previous = ErrorUtils.getGlobalHandler()
    ErrorUtils.setGlobalHandler((e, fatal) => {
      reportError(e, !!fatal)
      if (fatal) call('flush')
      previous(e, fatal)
    })
  }
  try {
    if (typeof HermesInternal !== 'undefined' && HermesInternal?.enablePromiseRejectionTracker) {
      HermesInternal.enablePromiseRejectionTracker({ allRejections: true, onUnhandled: (_id, e) => reportError(e, false, { unhandled_rejection: true }) })
    }
  } catch {}
}

export const Clearlook = {
  /** Starts Clearlook. Safe to call once; later calls are ignored. */
  init(key: string, options: ClearlookOptions = {}) {
    if (started) return
    started = true
    const n = native()
    if (n) {
      call('init', key, { ...options, wrapper: WRAPPER })
    } else {
      // Expo Go: events only, from JavaScript
      fallback = new Fallback(key, options.host || 'https://app.clearlook.dev', options.appId || 'host.exp.Exponent', Platform.OS === 'ios' ? 'ios' : 'android', WRAPPER)
      const tick = () => {
        void fallback?.flush()
        setTimeout(tick, (options.flushIntervalSec || 30) * 1000)
      }
      setTimeout(tick, (options.flushIntervalSec || 30) * 1000)
      fallback.track('$app_open', { cold: true })
    }
    if (options.crashes !== false) hookErrors()
  },
  track(name: string, props?: Record<string, unknown>) {
    fallback ? fallback.track(name, props) : call('track', name, props ?? null)
  },
  /** a screen your router can't report (tabs, sheets) */
  screen(name: string, props?: Record<string, unknown>) {
    fallback ? fallback.screenView(name) : call('screen', name, props ?? null)
  },
  identify(userId: string) {
    call('identify', userId)
  },
  reset() {
    call('reset')
  },
  setConsent(c: { analytics?: boolean; replay?: boolean; identify?: boolean }) {
    call('setConsent', c.analytics ?? true, c.replay ?? false, c.identify ?? false)
  },
  optOut() {
    call('optOut')
  },
  optIn() {
    call('optIn')
  },
  async isOptedOut(): Promise<boolean> {
    try {
      return !!(await native()?.isOptedOut?.())
    } catch {
      return false
    }
  },
  captureError(e: unknown, props?: Record<string, unknown>) {
    reportError(e, false, props)
  },
  addBreadcrumb(message: string, props?: Record<string, unknown>) {
    call('addBreadcrumb', message, props ?? null)
  },
  purchase(amount: number, currency: string, productId: string) {
    this.track('$purchase', { amount, currency, product_id: productId, store: 'app' })
  },
  flush() {
    fallback ? void fallback.flush() : call('flush')
  },
  /** a deliberate native crash, to check setup (debug builds only) */
  testCrash() {
    call('testCrash')
  },
  /** call before Linking.openURL(url) for a contact link: the channel is kept, never the number */
  contactTapped(url: string) {
    fallback ? fallback.contact(url) : call('contact', url)
  },
}

type NavRef = {
  isReady?: () => boolean
  getCurrentRoute: () => { name: string } | undefined
  addListener: (event: 'state', cb: () => void) => () => void
}

/**
 * Screens from React Navigation: call with your navigation container ref.
 * (Uses React's useEffect through the ref's own listener, so no React import is needed.)
 */
export function trackNavigation(ref: NavRef): () => void {
  let last = ''
  const report = () => {
    try {
      const name = ref.getCurrentRoute()?.name
      if (name && name !== last) {
        last = name
        Clearlook.screen(name)
      }
    } catch {}
  }
  if (!ref.isReady || ref.isReady()) report()
  return ref.addListener('state', report)
}

/** The hook form: const nav = useNavigationContainerRef(); useClearlookNavigation(nav) */
export function useClearlookNavigation(ref: NavRef) {
  // eslint-disable-next-line @typescript-eslint/no-var-requires
  const { useEffect } = require('react') as { useEffect: (f: () => void | (() => void), deps: unknown[]) => void }
  useEffect(() => trackNavigation(ref), [ref])
}

/** Expo Router: const path = usePathname(); useClearlookPathname(path) */
export function useClearlookPathname(pathname: string) {
  // eslint-disable-next-line @typescript-eslint/no-var-requires
  const { useEffect } = require('react') as { useEffect: (f: () => void, deps: unknown[]) => void }
  useEffect(() => {
    if (pathname) Clearlook.screen(pathname === '/' ? 'Home' : pathname)
  }, [pathname])
}

export default Clearlook
