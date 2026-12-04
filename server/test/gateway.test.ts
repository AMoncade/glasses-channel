import assert from 'node:assert/strict'
import { existsSync } from 'node:fs'
import { request } from 'node:http'
import { join } from 'node:path'
import { after, before, describe, test } from 'node:test'
import { authorize, createGateway, type AskEvent, type Gateway } from '../src/gateway.ts'
import type { PermissionMessage } from '../src/protocol.ts'
import { closePhone, connectPhone, isPhone, PNG_HEADER, TINY_JPEG, tempHome } from './helpers.ts'

const TOKEN = 'test-token-0123456789-0123456789-abcdef'

describe('authorize', () => {
  test('needs the exact bearer token', () => {
    assert.equal(authorize({}, TOKEN, []).ok, false)
    assert.equal(authorize({ authorization: TOKEN }, TOKEN, []).ok, false)
    assert.equal(authorize({ authorization: `Bearer ${TOKEN}x` }, TOKEN, []).ok, false)
    assert.equal(authorize({ authorization: `Bearer ${TOKEN}` }, TOKEN, []).ok, true)
  })

  test('checks the Tailscale login added by tailscale serve', () => {
    const h = (login: string) => ({ authorization: `Bearer ${TOKEN}`, 'tailscale-user-login': login })
    assert.deepEqual(authorize(h('Me@Example.com'), TOKEN, ['me@example.com']), { ok: true, login: 'me@example.com' })
    assert.deepEqual(authorize(h('other@example.com'), TOKEN, ['me@example.com']), {
      ok: false,
      status: 403,
      reason: 'tailscale login not allowed',
    })
    // No allowlist configured: any tailnet login holding the token.
    assert.equal(authorize(h('other@example.com'), TOKEN, []).ok, true)
  })
})

describe('gateway', () => {
  let gw: Gateway
  let port: number
  let inbox: string
  const asks: AskEvent[] = []
  const verdicts: PermissionMessage[] = []
  const auth = { Authorization: `Bearer ${TOKEN}` }

  before(async () => {
    inbox = join(tempHome(), 'inbox')
    gw = createGateway({
      port: 0,
      token: TOKEN,
      allowedLogins: ['me@example.com'],
      inboxDir: inbox,
      version: '9.9.9',
      handlers: {
        onAsk: ev => void asks.push(ev),
        onPermission: v => {
          verdicts.push(v)
          return v.request_id === 'abcde'
        },
        log: () => {},
      },
    })
    port = await gw.listen()
  })
  after(() => gw.close())

  const get = (path: string, headers: Record<string, string> = {}) =>
    new Promise<{ status: number; body: string }>((resolve, reject) => {
      const req = request({ host: '127.0.0.1', port, path, headers }, res => {
        let body = ''
        res.on('data', c => (body += c))
        res.on('end', () => resolve({ status: res.statusCode ?? 0, body }))
      })
      req.on('error', reject)
      req.end()
    })

  test('health answers without auth and reveals nothing secret', async () => {
    const r = await get('/health')
    assert.equal(r.status, 200)
    assert.deepEqual(JSON.parse(r.body), { ok: true, name: 'glasses-channel', version: '9.9.9' })
  })

  test('there is no route that hands out the token, even to a spoofed localhost Host header', async () => {
    // VisionClaude served the token to any request whose Host header said "localhost".
    for (const path of ['/token', '/', '/config', '/files/x.jpg']) {
      const r = await get(path, { Host: 'localhost' })
      assert.equal(r.status, 404, path)
      assert.ok(!r.body.includes(TOKEN), path)
    }
  })

  test('refuses a WebSocket without the token, even with Host: localhost', async () => {
    const r = await connectPhone(port, { Host: 'localhost' })
    assert.deepEqual(r, { refused: 401 })
    const bad = await connectPhone(port, { Authorization: 'Bearer nope' })
    assert.deepEqual(bad, { refused: 401 })
  })

  test('refuses a Tailscale login that is not allowed', async () => {
    const r = await connectPhone(port, { ...auth, 'Tailscale-User-Login': 'stranger@example.com' })
    assert.deepEqual(r, { refused: 403 })
  })

  test('accepts the token, greets, and passes a question with a photo to Claude', async () => {
    const p = await connectPhone(port, { ...auth, 'Tailscale-User-Login': 'me@example.com' })
    assert.ok(isPhone(p))
    assert.deepEqual(await p.next(m => m.type === 'hello'), { type: 'hello', server: 'glasses-channel', version: '9.9.9' })

    p.send({ type: 'ask', id: 'q1', text: '  What is this?  ', image: TINY_JPEG.toString('base64') })
    assert.deepEqual(await p.next(m => m.type === 'ack'), { type: 'ack', id: 'q1' })
    const ev = asks.at(-1)!
    assert.equal(ev.id, 'q1')
    assert.equal(ev.text, 'What is this?')
    assert.equal(ev.device, 'glasses')
    assert.ok(ev.imagePath && ev.imagePath.startsWith(inbox) && existsSync(ev.imagePath))
    await closePhone(p)
  })

  test('rejects bad messages without passing them on', async () => {
    const p = await connectPhone(port, auth)
    assert.ok(isPhone(p))
    const before = asks.length
    p.send({ type: 'ask', id: 'q2', text: 'png?', image: PNG_HEADER.toString('base64') })
    assert.match((await p.next(m => m.type === 'error')).message, /JPEG/)
    p.send({ type: 'ask', id: 'q3', text: '   ' })
    assert.match((await p.next(m => m.type === 'error')).message, /text or an image/)
    p.ws.send('not json')
    assert.match((await p.next(m => m.type === 'error')).message, /JSON/)
    p.send({ type: 'permission', request_id: 'abcdl', behavior: 'allow' }) // "l" is never in an id
    assert.match((await p.next(m => m.type === 'error')).message, /bad message/)
    assert.equal(asks.length, before)
    await closePhone(p)
  })

  test('forwards permission verdicts and reports unknown ids', async () => {
    const p = await connectPhone(port, auth)
    assert.ok(isPhone(p))
    p.send({ type: 'permission', request_id: 'abcde', behavior: 'allow' })
    p.send({ type: 'permission', request_id: 'zzzzz', behavior: 'deny' })
    assert.match((await p.next(m => m.type === 'error')).message, /no pending request zzzzz/)
    assert.deepEqual(verdicts.slice(-2), [
      { type: 'permission', request_id: 'abcde', behavior: 'allow' },
      { type: 'permission', request_id: 'zzzzz', behavior: 'deny' },
    ])
    await closePhone(p)
  })

  test('queues replies while no phone is connected and delivers them on reconnect', async () => {
    // The server sees the previous test's close a moment after the client does.
    for (let i = 0; i < 50 && gw.clientCount() > 0; i++) await new Promise(r => setTimeout(r, 20))
    assert.equal(gw.clientCount(), 0)
    assert.equal(gw.broadcast({ type: 'reply', text: 'kept for later', at: 'now' }, { queue: true }), 0)
    assert.equal(gw.broadcast({ type: 'reply', text: 'dropped', at: 'now' }), 0)
    const p = await connectPhone(port, auth)
    assert.ok(isPhone(p))
    assert.equal((await p.next(m => m.type === 'reply')).text, 'kept for later')
    await new Promise(r => setTimeout(r, 100))
    assert.equal(p.messages.filter(m => m.type === 'reply').length, 0)
    await closePhone(p)
  })
})
