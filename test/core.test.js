const test = require('node:test')
const assert = require('node:assert')
const { parseStack } = require('../lib/stack')
const { contactChannel } = require('../lib/channel')
const { Fallback } = require('../lib/fallback')

test('Hermes and JSC stacks', () => {
  const h = parseStack(`Error: Basket is empty
    at pay (address at index.android.bundle:1:23456)
    at anonymous (/data/user/0/com.shop/files/index.android.bundle:1:999)
    at apply (native)`)
  assert.deepStrictEqual(h[0], { module: '', function: 'pay', file: 'index.android.bundle', line: 1, column: 23456, in_app: true })
  assert.strictEqual(h[1].file, 'index.android.bundle')
  const j = parseStack('pay@http://localhost:8081/index.bundle:10:5\n@[native code]')
  assert.strictEqual(j[0].function, 'pay')
  assert.strictEqual(j[0].file, 'index.bundle')
})

test('contact channels', () => {
  assert.strictEqual(contactChannel('https://wa.me/2348012345678'), 'whatsapp')
  assert.strictEqual(contactChannel('tel:+234'), 'phone')
  assert.strictEqual(contactChannel('mailto:a@b.c'), 'email')
  assert.strictEqual(contactChannel('https://t.me/x'), 'telegram')
  assert.strictEqual(contactChannel('https://example.com/wa.me'), null)
})

test('Expo Go sender: schema, contact keeps the channel only, 401 pauses', async () => {
  const sent = []
  let status = 202
  global.fetch = async (url, init) => { sent.push({ url, init }); return { status, headers: { get: () => null } } }
  const f = new Fallback('pk_live_x', 'https://app.clearlook.dev/', 'host.exp.Exponent', 'android', 'react-native/1.0.0')
  f.screenView('Checkout')
  f.screenView('Checkout') // once only
  f.contact('https://wa.me/2348012345678?text=hello')
  f.track('order_placed', { value: 5000 })
  await f.flush()
  assert.strictEqual(sent.length, 1)
  assert.strictEqual(sent[0].url, 'https://app.clearlook.dev/api/mobile/v1/batch')
  assert.strictEqual(sent[0].init.headers['X-Clearlook-Sdk'], 'react-native/1.0.0+android/js')
  const body = JSON.parse(sent[0].init.body)
  assert.strictEqual(body.events.length, 3)
  const contact = body.events.find((e) => e.event === '$contact')
  assert.deepStrictEqual(contact.props, { channel: 'whatsapp', screen: 'Checkout' })
  assert.ok(!sent[0].init.body.includes('2348012345678'))
  status = 401
  f.track('x'); await f.flush()
  f.track('y'); await f.flush()
  assert.strictEqual(sent.length, 2) // paused after the 401
})
