/** A JavaScript stack, as the crash report's frames (innermost first). Hermes and JSC both. */
export type Frame = { module: string; function: string; file: string; line: number; column: number; in_app: boolean }

const hermes = /^\s*at\s+(?:(.*?)\s+\()?(?:address at\s+)?(.+?):(\d+):(\d+)\)?\s*$/ // at fn (address at index.android.bundle:1:2345)
const jsc = /^\s*(.*?)@(.+?):(\d+):(\d+)\s*$/ // fn@file:1:2345

export function parseStack(stack: string | undefined): Frame[] {
  if (!stack) return []
  const out: Frame[] = []
  for (const line of stack.split('\n')) {
    const m = hermes.exec(line) || jsc.exec(line)
    if (!m) continue
    const fn = (m[1] || '').trim()
    let file = m[2].trim()
    // the bundle's own frames: its file name, so they meet its uploaded source map
    if (/\.(android\.bundle|bundle|jsbundle)$/.test(file)) file = file.split('/').pop() as string
    const native = file === 'native' || file.startsWith('[native')
    out.push({ module: '', function: fn || '?', file, line: Number(m[3]), column: Number(m[4]), in_app: !native && !/node_modules/.test(file) })
    if (out.length >= 200) break
  }
  return out
}
