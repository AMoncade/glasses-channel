// The phone's way in: an HTTP server on 127.0.0.1 with one WebSocket route.
// The phone reaches it through `tailscale serve`, never directly over the LAN.
import { createHash, timingSafeEqual } from 'node:crypto'
import { createServer, type IncomingHttpHeaders } from 'node:http'
import type { AddressInfo } from 'node:net'
import { WebSocketServer, WebSocket } from 'ws'
import { ImageError, pruneInbox, saveImage } from './inbox.ts'
import { PhoneMessage, type PermissionMessage, type ServerMessage } from './protocol.ts'

export const MAX_MESSAGE_BYTES = 8 * 1024 * 1024
const QUEUE_TTL_MS = 10 * 60 * 1000
const QUEUE_MAX = 20
const HEARTBEAT_MS = 30 * 1000

export type AskEvent = { id: string; text: string; device: 'glasses' | 'phone'; imagePath?: string }

export type GatewayHandlers = {
  onAsk: (ask: AskEvent) => void | Promise<void>
  /** Returns false when the request id is not pending. */
  onPermission: (verdict: PermissionMessage) => boolean
  /** Called for each new phone connection, after queued messages are flushed. */
  onConnect?: (send: (msg: ServerMessage) => void) => void
  log: (msg: string) => void
}

export type GatewayOptions = {
  host?: string
  port: number
  token: string
  allowedLogins: string[]
  inboxDir: string
  version: string
  handlers: GatewayHandlers
}

export type AuthResult = { ok: true; login?: string } | { ok: false; status: 401 | 403; reason: string }

const sha256 = (s: string) => createHash('sha256').update(s).digest()

/**
 * Token in the Authorization header only: browsers cannot set it on a WebSocket, so a web
 * page open on the PC cannot reach this server. The Tailscale-User-Login header is added by
 * `tailscale serve`; when it is present it must be one of the allowed logins.
 */
export function authorize(headers: IncomingHttpHeaders, token: string, allowedLogins: string[]): AuthResult {
  const auth = headers.authorization
  if (typeof auth !== 'string' || !auth.startsWith('Bearer ')) return { ok: false, status: 401, reason: 'missing token' }
  if (!timingSafeEqual(sha256(auth.slice(7).trim()), sha256(token))) return { ok: false, status: 401, reason: 'bad token' }
  const raw = headers['tailscale-user-login']
  const login = typeof raw === 'string' && raw.length > 0 ? raw.toLowerCase() : undefined
  if (login !== undefined && allowedLogins.length > 0 && !allowedLogins.includes(login)) {
    return { ok: false, status: 403, reason: `tailscale login not allowed` }
  }
  return login === undefined ? { ok: true } : { ok: true, login }
}

export function createGateway(opts: GatewayOptions) {
  const { handlers } = opts
  const clients = new Set<WebSocket>()
  const alive = new WeakMap<WebSocket, boolean>()
  let queue: { msg: ServerMessage; at: number }[] = []

  const http = createServer((req, res) => {
    const path = new URL(req.url ?? '/', 'http://localhost').pathname
    if (req.method === 'GET' && path === '/health') {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ ok: true, name: 'glasses-channel', version: opts.version }))
      return
    }
    res.writeHead(404, { 'content-type': 'text/plain' })
    res.end('not found')
  })

  const wss = new WebSocketServer({ noServer: true, maxPayload: MAX_MESSAGE_BYTES })

  http.on('upgrade', (req, socket, head) => {
    const reject = (status: number, text: string) => {
      socket.end(`HTTP/1.1 ${status} ${text}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`)
    }
    const path = new URL(req.url ?? '/', 'http://localhost').pathname
    if (path !== '/ws') return reject(404, 'Not Found')
    const auth = authorize(req.headers, opts.token, opts.allowedLogins)
    if (!auth.ok) {
      handlers.log(`refused connection: ${auth.reason}`)
      return reject(auth.status, auth.status === 401 ? 'Unauthorized' : 'Forbidden')
    }
    wss.handleUpgrade(req, socket, head, ws => onConnection(ws, auth.login))
  })

  const send = (ws: WebSocket, msg: ServerMessage) => {
    if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(msg))
  }

  function onConnection(ws: WebSocket, login: string | undefined) {
    clients.add(ws)
    alive.set(ws, true)
    handlers.log(`phone connected${login ? ` (${login})` : ''}, ${clients.size} open`)
    send(ws, { type: 'hello', server: 'glasses-channel', version: opts.version })

    const now = Date.now()
    for (const q of queue) if (now - q.at < QUEUE_TTL_MS) send(ws, q.msg)
    queue = []
    handlers.onConnect?.(msg => send(ws, msg))

    ws.on('pong', () => alive.set(ws, true))
    ws.on('close', () => {
      clients.delete(ws)
      handlers.log(`phone disconnected, ${clients.size} open`)
    })
    ws.on('error', e => handlers.log(`socket error: ${e.message}`))
    ws.on('message', (data, isBinary) => {
      if (isBinary) return send(ws, { type: 'error', message: 'send JSON text frames' })
      void handle(ws, data.toString())
    })
  }

  async function handle(ws: WebSocket, raw: string) {
    let json: unknown
    try {
      json = JSON.parse(raw)
    } catch {
      return send(ws, { type: 'error', message: 'message is not JSON' })
    }
    const parsed = PhoneMessage.safeParse(json)
    if (!parsed.success) {
      return send(ws, { type: 'error', message: `bad message: ${parsed.error.issues[0]?.message ?? 'invalid'}` })
    }
    const msg = parsed.data
    switch (msg.type) {
      case 'ping':
        return send(ws, { type: 'pong' })
      case 'permission':
        if (!handlers.onPermission(msg)) send(ws, { type: 'error', message: `no pending request ${msg.request_id}` })
        return
      case 'ask': {
        let imagePath: string | undefined
        if (msg.image !== undefined) {
          try {
            imagePath = saveImage(opts.inboxDir, msg.image)
            pruneInbox(opts.inboxDir)
          } catch (e) {
            const message = e instanceof ImageError ? e.message : 'could not save image'
            handlers.log(`image refused: ${e instanceof Error ? e.message : e}`)
            return send(ws, { type: 'error', id: msg.id, message })
          }
        }
        const ev: AskEvent = { id: msg.id, text: msg.text.trim(), device: msg.device }
        if (imagePath) ev.imagePath = imagePath
        await handlers.onAsk(ev)
        return send(ws, { type: 'ack', id: msg.id })
      }
      default: {
        const unhandled: never = msg
        return unhandled
      }
    }
  }

  /** Send to every open phone. With queue=true, keep it for the next connection if none is open. */
  function broadcast(msg: ServerMessage, options: { queue?: boolean } = {}): number {
    let n = 0
    for (const ws of clients) {
      if (ws.readyState === WebSocket.OPEN) {
        ws.send(JSON.stringify(msg))
        n++
      }
    }
    if (n === 0 && options.queue) {
      queue.push({ msg, at: Date.now() })
      if (queue.length > QUEUE_MAX) queue = queue.slice(-QUEUE_MAX)
    }
    return n
  }

  // Phones on LTE drop silently; ping them and close the ones that stop answering.
  const heartbeat = setInterval(() => {
    for (const ws of clients) {
      if (alive.get(ws) === false) {
        ws.terminate()
        continue
      }
      alive.set(ws, false)
      ws.ping()
    }
  }, HEARTBEAT_MS)
  heartbeat.unref()

  return {
    listen(): Promise<number> {
      return new Promise((resolve, reject) => {
        http.once('error', reject)
        http.listen(opts.port, opts.host ?? '127.0.0.1', () => {
          http.off('error', reject)
          resolve((http.address() as AddressInfo).port)
        })
      })
    },
    close(): Promise<void> {
      clearInterval(heartbeat)
      for (const ws of clients) ws.terminate()
      return new Promise(resolve => http.close(() => resolve()))
    },
    broadcast,
    clientCount: () => clients.size,
  }
}

export type Gateway = ReturnType<typeof createGateway>
