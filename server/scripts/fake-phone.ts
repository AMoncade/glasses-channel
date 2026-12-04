// Pretend to be the phone app, to test the channel without an iPhone.
//   node scripts/fake-phone.ts "What is this?" [photo.jpg] [--url wss://...] [--once]
// Prints Claude's replies; asks y/n in the terminal for permission requests.
// --once: exit 20 s after the last reply.
import { readFileSync } from 'node:fs'
import { createInterface } from 'node:readline/promises'
import WebSocket from 'ws'
import { loadConfig, loadOrCreateToken, readRuntime } from '../src/config.ts'

const argv = process.argv.slice(2)
const once = argv.includes('--once')
const urlIdx = argv.indexOf('--url')
const explicitUrl = urlIdx >= 0 ? argv[urlIdx + 1] : undefined
const positional = argv.filter((a, i) => !a.startsWith('--') && (urlIdx < 0 || i !== urlIdx + 1))
const [text = '', imageFile] = positional
if (!text && !imageFile) {
  process.stderr.write('usage: node scripts/fake-phone.ts "question" [photo.jpg] [--url wss://...] [--once]\n')
  process.exit(2)
}

const cfg = loadConfig()
const token = loadOrCreateToken(cfg)
const port = readRuntime(cfg)?.port ?? cfg.port
const url = explicitUrl ?? `ws://127.0.0.1:${port}/ws`
const id = `fake-${Date.now()}`
const rl = createInterface({ input: process.stdin, output: process.stdout })
let quitTimer: NodeJS.Timeout | undefined

const ws = new WebSocket(url, { headers: { Authorization: `Bearer ${token}` } })

ws.on('unexpected-response', (_req, res) => {
  process.stderr.write(`server refused the connection: HTTP ${res.statusCode}\n`)
  process.exit(1)
})
ws.on('error', e => {
  process.stderr.write(`cannot reach ${url}: ${e.message}\n(is Claude Code running with the glasses channel?)\n`)
  process.exit(1)
})
ws.on('open', () => {
  const ask: Record<string, unknown> = { type: 'ask', id, text, device: 'phone' }
  if (imageFile) ask.image = readFileSync(imageFile).toString('base64')
  ws.send(JSON.stringify(ask))
  process.stdout.write(`you: ${text || '(photo)'}${imageFile ? ` [${imageFile}]` : ''}\n`)
})
ws.on('close', () => process.exit(0))
ws.on('message', async data => {
  const m = JSON.parse(data.toString())
  switch (m.type) {
    case 'hello':
      return process.stdout.write(`connected to ${m.server} ${m.version}\n`)
    case 'ack':
      return process.stdout.write('(delivered to Claude)\n')
    case 'reply':
      process.stdout.write(`claude: ${m.text}\n`)
      if (once) {
        clearTimeout(quitTimer)
        quitTimer = setTimeout(() => ws.close(), 20_000)
      }
      return
    case 'permission_request': {
      clearTimeout(quitTimer)
      process.stdout.write(`\nClaude asks permission: ${m.tool_name} — ${m.description}\n${m.input_preview}\n`)
      const answer = (await rl.question('allow? [y/n] ')).trim().toLowerCase()
      ws.send(JSON.stringify({ type: 'permission', request_id: m.request_id, behavior: answer.startsWith('y') ? 'allow' : 'deny' }))
      return
    }
    case 'permission_done':
      return process.stdout.write(`(permission ${m.request_id}: ${m.behavior})\n`)
    case 'error':
      return process.stdout.write(`error: ${m.message}\n`)
  }
})
