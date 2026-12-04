import { once } from 'node:events'
import { mkdtempSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import WebSocket from 'ws'

export const tempHome = () => mkdtempSync(join(tmpdir(), 'glasses-channel-test-'))

/** Smallest thing that passes the JPEG check: SOI + APP0 marker bytes and an EOI. */
export const TINY_JPEG = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0xff, 0xd9])
export const PNG_HEADER = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])

export type Phone = {
  ws: WebSocket
  messages: any[]
  next: (pred: (m: any) => boolean, ms?: number) => Promise<any>
  send: (m: unknown) => void
}

/** Connect like the app does. Resolves with the HTTP status if the server refuses the upgrade. */
export function connectPhone(port: number, headers: Record<string, string>): Promise<Phone | { refused: number }> {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(`ws://127.0.0.1:${port}/ws`, { headers })
    const messages: any[] = []
    const waiters: { pred: (m: any) => boolean; resolve: (m: any) => void }[] = []
    ws.on('message', d => {
      const m = JSON.parse(d.toString())
      messages.push(m)
      for (const w of [...waiters]) {
        if (w.pred(m)) {
          waiters.splice(waiters.indexOf(w), 1)
          w.resolve(m)
        }
      }
    })
    ws.on('unexpected-response', (_req, res) => resolve({ refused: res.statusCode ?? 0 }))
    ws.on('error', reject)
    ws.on('open', () =>
      resolve({
        ws,
        messages,
        send: m => ws.send(JSON.stringify(m)),
        next: (pred, ms = 5000) =>
          new Promise((res, rej) => {
            const hit = messages.find(pred)
            if (hit) {
              messages.splice(messages.indexOf(hit), 1)
              return res(hit)
            }
            const t = setTimeout(() => rej(new Error('timed out waiting for a message')), ms)
            waiters.push({
              pred,
              resolve: m => {
                clearTimeout(t)
                messages.splice(messages.indexOf(m), 1)
                res(m)
              },
            })
          }),
      }),
    )
  })
}

export async function closePhone(p: Phone) {
  if (p.ws.readyState === WebSocket.CLOSED) return
  p.ws.close()
  await once(p.ws, 'close')
}

export function isPhone(x: Phone | { refused: number }): x is Phone {
  return 'ws' in x
}
