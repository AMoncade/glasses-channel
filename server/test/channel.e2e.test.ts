// End to end: start src/main.ts the way Claude Code does (MCP over stdio), play Claude Code
// with an MCP client, and play the phone with a WebSocket.
import assert from 'node:assert/strict'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { after, before, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import { LATEST_PROTOCOL_VERSION, SUPPORTED_PROTOCOL_VERSIONS } from '@modelcontextprotocol/sdk/types.js'
import { closePhone, connectPhone, isPhone, TINY_JPEG, tempHome, type Phone } from './helpers.ts'

const MAIN = fileURLToPath(new URL('../src/main.ts', import.meta.url))

let home: string
let client: Client
let port: number
let token: string
const notes: { method: string; params?: any }[] = []

function nextNote(method: string, ms = 5000): Promise<any> {
  return new Promise((resolve, reject) => {
    const start = Date.now()
    const tick = () => {
      const i = notes.findIndex(n => n.method === method)
      if (i >= 0) return resolve(notes.splice(i, 1)[0]!.params)
      if (Date.now() - start > ms) return reject(new Error(`no ${method} within ${ms} ms`))
      setTimeout(tick, 10)
    }
    tick()
  })
}

before(async () => {
  home = tempHome()
  writeFileSync(join(home, 'config.json'), JSON.stringify({ port: 0 }))
  client = new Client({ name: 'fake-claude-code', version: '0.0.0' }, { capabilities: {} })
  client.fallbackNotificationHandler = async n => void notes.push(n)
  await client.connect(
    new StdioClientTransport({
      command: process.execPath,
      args: [MAIN],
      env: { ...process.env, GLASSES_CHANNEL_HOME: home } as Record<string, string>,
      stderr: 'ignore',
    }),
  )
  const runtimeFile = join(home, 'runtime.json')
  for (let i = 0; i < 100 && !existsSync(runtimeFile); i++) await new Promise(r => setTimeout(r, 20))
  port = JSON.parse(readFileSync(runtimeFile, 'utf8')).port
  token = readFileSync(join(home, 'token'), 'utf8').trim()
})

after(async () => {
  await client.close()
})

async function phone(): Promise<Phone> {
  const p = await connectPhone(port, { Authorization: `Bearer ${token}` })
  assert.ok(isPhone(p))
  await p.next(m => m.type === 'hello')
  return p
}

test('never negotiates MCP revision 2026-07-28 (Claude Code ignores such channels)', () => {
  assert.ok(!(SUPPORTED_PROTOCOL_VERSIONS as readonly string[]).includes('2026-07-28'))
  assert.notEqual(LATEST_PROTOCOL_VERSION, '2026-07-28')
})

test('declares the channel and permission-relay capabilities and the reply tool', async () => {
  const caps = client.getServerCapabilities()
  assert.deepEqual(caps?.experimental, { 'claude/channel': {}, 'claude/channel/permission': {} })
  assert.equal(client.getServerVersion()?.name, 'glasses')
  assert.match(client.getInstructions() ?? '', /read aloud/)
  const { tools } = await client.listTools()
  assert.deepEqual(tools.map(t => t.name), ['reply'])
})

test('a question with a photo reaches Claude, and the reply reaches the phone', async () => {
  const p = await phone()
  p.send({ type: 'ask', id: 'q1', text: "C'est quoi ça?", image: TINY_JPEG.toString('base64'), device: 'glasses' })
  await p.next(m => m.type === 'ack' && m.id === 'q1')

  const ev = await nextNote('notifications/claude/channel')
  assert.equal(ev.content, "C'est quoi ça?")
  assert.equal(ev.meta.chat_id, 'glasses')
  assert.equal(ev.meta.message_id, 'q1')
  assert.equal(ev.meta.device, 'glasses')
  assert.ok(existsSync(ev.meta.image_path))
  assert.deepEqual(readFileSync(ev.meta.image_path), TINY_JPEG)
  for (const key of Object.keys(ev.meta)) assert.match(key, /^[A-Za-z0-9_]+$/, `meta key ${key} would be dropped`)

  const res = await client.callTool({ name: 'reply', arguments: { text: "C'est une tasse.", reply_to: 'q1' } })
  assert.deepEqual(res.content, [{ type: 'text', text: 'sent' }])
  const reply = await p.next(m => m.type === 'reply')
  assert.equal(reply.text, "C'est une tasse.")
  assert.equal(reply.reply_to, 'q1')
  await closePhone(p)
})

test('a photo with no words still reaches Claude', async () => {
  const p = await phone()
  p.send({ type: 'ask', id: 'q2', image: TINY_JPEG.toString('base64') })
  await p.next(m => m.type === 'ack')
  const ev = await nextNote('notifications/claude/channel')
  assert.equal(ev.content, '(no words, only a photo)')
  assert.ok(ev.meta.image_path)
  await closePhone(p)
})

test('permission prompts go to the phone and its answer goes back to Claude Code', async () => {
  const p = await phone()
  await client.notification({
    method: 'notifications/claude/channel/permission_request',
    params: { request_id: 'fghij', tool_name: 'Bash', description: 'Run a command', input_preview: '{"command":"dir"}' },
  } as any)
  const req = await p.next(m => m.type === 'permission_request')
  assert.deepEqual(req, {
    type: 'permission_request',
    request_id: 'fghij',
    tool_name: 'Bash',
    description: 'Run a command',
    input_preview: '{"command":"dir"}',
  })

  p.send({ type: 'permission', request_id: 'fghij', behavior: 'deny' })
  assert.deepEqual(await nextNote('notifications/claude/channel/permission'), { request_id: 'fghij', behavior: 'deny' })
  assert.deepEqual(await p.next(m => m.type === 'permission_done'), {
    type: 'permission_done',
    request_id: 'fghij',
    behavior: 'deny',
  })

  // Answering twice does nothing more.
  p.send({ type: 'permission', request_id: 'fghij', behavior: 'allow' })
  assert.match((await p.next(m => m.type === 'error')).message, /no pending request/)
  await new Promise(r => setTimeout(r, 100))
  assert.equal(notes.filter(n => n.method === 'notifications/claude/channel/permission').length, 0)
  await closePhone(p)
})

test('a permission request sent while the phone is away is shown when it reconnects', async () => {
  await client.notification({
    method: 'notifications/claude/channel/permission_request',
    params: { request_id: 'kmnop', tool_name: 'Write', description: 'Write a file', input_preview: '{}' },
  } as any)
  await new Promise(r => setTimeout(r, 100))
  const p = await phone()
  assert.equal((await p.next(m => m.type === 'permission_request')).request_id, 'kmnop')
  p.send({ type: 'permission', request_id: 'kmnop', behavior: 'allow' })
  assert.deepEqual(await nextNote('notifications/claude/channel/permission'), { request_id: 'kmnop', behavior: 'allow' })
  await closePhone(p)
})

test('a reply with nobody connected is queued, and says so', async () => {
  for (let i = 0; i < 50; i++) await new Promise(r => setTimeout(r, 10))
  const res = await client.callTool({ name: 'reply', arguments: { text: 'Plus tard.' } })
  assert.match((res.content as any)[0].text, /^queued/)
  const p = await phone()
  assert.equal((await p.next(m => m.type === 'reply')).text, 'Plus tard.')
  await closePhone(p)
})
