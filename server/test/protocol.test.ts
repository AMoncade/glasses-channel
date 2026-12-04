// The shared examples in protocol/examples.json, seen from the server side.
// The iPhone app checks the same file (ios/GlassesChannelTests/ProtocolTests.swift).
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { pairingLink } from '../src/pairing.ts'
import { PhoneMessage, SERVER_MESSAGE_TYPES, type ServerMessage } from '../src/protocol.ts'

const examples = JSON.parse(readFileSync(new URL('../../protocol/examples.json', import.meta.url), 'utf8')) as {
  phoneToServer: unknown[]
  serverToPhone: { type: string }[]
}

// Compile-time: the list and the union name the same types, in both directions.
type Listed = (typeof SERVER_MESSAGE_TYPES)[number]
const _everyUnionTypeIsListed: Listed = 'hello' as ServerMessage['type']
const _everyListedTypeIsInUnion: ServerMessage['type'] = 'hello' as Listed
void _everyUnionTypeIsListed
void _everyListedTypeIsInUnion

test('every phone example is accepted by the server', () => {
  for (const ex of examples.phoneToServer) {
    const r = PhoneMessage.safeParse(ex)
    assert.ok(r.success, `${JSON.stringify(ex)}: ${r.success ? '' : r.error.issues[0]?.message}`)
  }
})

test('the examples cover every server message type, and only those', () => {
  const seen = new Set(examples.serverToPhone.map(m => m.type))
  assert.deepEqual([...seen].sort(), [...SERVER_MESSAGE_TYPES].sort())
})

test('the pairing link carries the URL and token the app expects', () => {
  const token = 'x'.repeat(43)
  const link = pairingLink('wss://pc.example.ts.net/ws', token)
  assert.equal(link, `glasseschannel://pair?url=wss%3A%2F%2Fpc.example.ts.net%2Fws&token=${token}`)
  const parsed = new URL(link)
  assert.equal(parsed.protocol, 'glasseschannel:')
  assert.equal(parsed.host, 'pair')
  assert.equal(parsed.searchParams.get('url'), 'wss://pc.example.ts.net/ws')
  assert.equal(parsed.searchParams.get('token'), token)
})
