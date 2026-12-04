// The channel alone, over an in-memory MCP link: how permission prompts are tracked.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { InMemoryTransport } from '@modelcontextprotocol/sdk/inMemory.js'
import { createChannel } from '../src/channel.ts'
import type { ServerMessage } from '../src/protocol.ts'

async function setup(settledAfterMs: number) {
  const sent: ServerMessage[] = []
  const channel = createChannel({
    version: '0.0.0',
    broadcast: msg => {
      sent.push(msg)
      return 1
    },
    gatewayProblem: () => null,
    log: () => {},
    settledAfterMs,
  })
  const client = new Client({ name: 'fake-claude-code', version: '0' }, { capabilities: {} })
  const [a, b] = InMemoryTransport.createLinkedPair()
  await Promise.all([channel.mcp.connect(a), client.connect(b)])
  const request = async (request_id: string) => {
    await client.notification({
      method: 'notifications/claude/channel/permission_request',
      params: { request_id, tool_name: 'Read', description: 'Read a file', input_preview: '{}' },
    } as any)
    await new Promise(r => setTimeout(r, 20))
  }
  const resent = () => {
    const out: ServerMessage[] = []
    channel.resendPending(m => out.push(m))
    return out
  }
  return { channel, client, sent, request, resent }
}

test('a reply closes prompts that were answered at the terminal, so a reconnecting phone is not asked again', async () => {
  const { client, sent, request, resent } = await setup(0)
  await request('abcde')
  assert.equal(resent().length, 1)

  await client.callTool({ name: 'reply', arguments: { text: 'Done.' } })
  assert.ok(sent.some(m => m.type === 'permission_closed' && m.request_id === 'abcde'))
  assert.deepEqual(resent(), [])
  await client.close()
})

test('a reply sent alongside a fresh prompt leaves that prompt open', async () => {
  const { client, sent, request, resent } = await setup(60_000)
  await request('fghij')
  await client.callTool({ name: 'reply', arguments: { text: 'Je regarde ça.' } })
  assert.equal(sent.filter(m => m.type === 'permission_closed').length, 0)
  assert.equal(resent().length, 1)
  assert.equal(
    sent.find(m => m.type === 'permission_request')?.type,
    'permission_request',
  )
  await client.close()
})
