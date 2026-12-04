import assert from 'node:assert/strict'
import { existsSync, readFileSync, readdirSync, utimesSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import { MAX_IMAGE_BYTES, pruneInbox, saveImage } from '../src/inbox.ts'
import { PNG_HEADER, TINY_JPEG, tempHome } from './helpers.ts'

test('saves a JPEG and returns its path', () => {
  const dir = join(tempHome(), 'inbox')
  const path = saveImage(dir, TINY_JPEG.toString('base64'))
  assert.ok(existsSync(path))
  assert.deepEqual(readFileSync(path), TINY_JPEG)
  assert.ok(path.endsWith('.jpg'))
})

test('refuses non-JPEG, empty, oversized and non-base64 images', () => {
  const dir = join(tempHome(), 'inbox')
  assert.throws(() => saveImage(dir, PNG_HEADER.toString('base64')), /JPEG/)
  assert.throws(() => saveImage(dir, ''), /empty/)
  assert.throws(() => saveImage(dir, Buffer.alloc(MAX_IMAGE_BYTES + 3, 0xff).toString('base64')), /too large/)
  assert.throws(() => saveImage(dir, '../../etc/passwd'), /base64/)
  assert.equal(existsSync(dir) ? readdirSync(dir).length : 0, 0)
})

test('prunes old photos and keeps at most maxFiles', () => {
  const dir = tempHome()
  const now = Date.now()
  for (let i = 0; i < 5; i++) {
    const p = join(dir, `p${i}.jpg`)
    writeFileSync(p, TINY_JPEG)
    const t = (now - i * 60_000) / 1000
    utimesSync(p, t, t)
  }
  const old = join(dir, 'old.jpg')
  writeFileSync(old, TINY_JPEG)
  utimesSync(old, (now - 2 * 86_400_000) / 1000, (now - 2 * 86_400_000) / 1000)
  writeFileSync(join(dir, 'notes.txt'), 'not a photo')

  const removed = pruneInbox(dir, 86_400_000, 3, now)
  assert.equal(removed, 3) // old.jpg + the two oldest of p0..p4
  assert.deepEqual(readdirSync(dir).sort(), ['notes.txt', 'p0.jpg', 'p1.jpg', 'p2.jpg'])
})
