// Photos from the phone are written here, then Claude reads them by path.
import { randomBytes } from 'node:crypto'
import { mkdirSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

export const MAX_IMAGE_BYTES = 6 * 1024 * 1024
/** Longest base64 string that can decode to MAX_IMAGE_BYTES. */
export const MAX_IMAGE_BASE64 = Math.ceil(MAX_IMAGE_BYTES / 3) * 4

export class ImageError extends Error {}

export function isJpeg(buf: Buffer): boolean {
  return buf.length > 3 && buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff
}

/** Decode a base64 JPEG, refuse anything else, and return the saved file's path. */
export function saveImage(dir: string, base64: string, now: Date = new Date()): string {
  if (base64.length > MAX_IMAGE_BASE64) throw new ImageError('image too large')
  if (!/^[A-Za-z0-9+/]*={0,2}$/.test(base64)) throw new ImageError('image is not valid base64')
  const buf = Buffer.from(base64, 'base64')
  if (buf.length === 0) throw new ImageError('image is empty')
  if (buf.length > MAX_IMAGE_BYTES) throw new ImageError('image too large')
  if (!isJpeg(buf)) throw new ImageError('image must be a JPEG')
  mkdirSync(dir, { recursive: true })
  const stamp = now.toISOString().replace(/[:.]/g, '-')
  const path = join(dir, `${stamp}-${randomBytes(3).toString('hex')}.jpg`)
  writeFileSync(path, buf)
  return path
}

/** Delete photos older than maxAgeMs, and the oldest ones beyond maxFiles. */
export function pruneInbox(dir: string, maxAgeMs = 24 * 60 * 60 * 1000, maxFiles = 200, now = Date.now()): number {
  let entries: { path: string; mtime: number }[]
  try {
    entries = readdirSync(dir)
      .filter(n => n.endsWith('.jpg'))
      .map(n => {
        const path = join(dir, n)
        return { path, mtime: statSync(path).mtimeMs }
      })
  } catch {
    return 0
  }
  entries.sort((a, b) => b.mtime - a.mtime)
  let removed = 0
  entries.forEach((e, i) => {
    if (i >= maxFiles || now - e.mtime > maxAgeMs) {
      try {
        rmSync(e.path)
        removed++
      } catch {
        // a file Claude is reading may be locked on Windows; try again next time
      }
    }
  })
  return removed
}
