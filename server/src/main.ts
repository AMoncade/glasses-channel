// Entry point Claude Code starts over stdio (see .mcp.json). stdout carries MCP: log to stderr only.
import { readFileSync } from 'node:fs'
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js'
import { createChannel } from './channel.ts'
import { createLogger, loadConfig, loadOrCreateToken, writeRuntime } from './config.ts'
import { createGateway } from './gateway.ts'

const version: string = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')).version
const cfg = loadConfig()
const token = loadOrCreateToken(cfg)
const log = createLogger(cfg.logFile)
let gatewayProblem: string | null = null

const channel = createChannel({
  version,
  broadcast: (msg, options) => gateway.broadcast(msg, options),
  gatewayProblem: () => gatewayProblem,
  log,
})

const gateway = createGateway({
  port: cfg.port,
  token,
  allowedLogins: cfg.allowedLogins,
  inboxDir: cfg.inboxDir,
  version,
  handlers: {
    onAsk: ev => channel.deliverAsk(ev),
    onPermission: v => channel.applyVerdict(v),
    onConnect: send => channel.resendPending(send),
    log,
  },
})

let closing = false
async function shutdown(why: string) {
  if (closing) return
  closing = true
  log(`stopping (${why})`)
  await gateway.close().catch(() => {})
  process.exit(0)
}

await channel.mcp.connect(new StdioServerTransport())
channel.mcp.onclose = () => void shutdown('Claude Code closed the connection')
process.stdin.on('end', () => void shutdown('stdin ended'))
process.on('SIGINT', () => void shutdown('SIGINT'))
process.on('SIGTERM', () => void shutdown('SIGTERM'))

try {
  const port = await gateway.listen()
  writeRuntime(cfg, { port, pid: process.pid })
  log(`v${version} listening on 127.0.0.1:${port}`)
} catch (e) {
  const code = (e as NodeJS.ErrnoException).code
  gatewayProblem =
    code === 'EADDRINUSE'
      ? `port ${cfg.port} is already in use (another Claude Code session probably has the glasses channel open)`
      : `phone gateway failed to start: ${e instanceof Error ? e.message : e}`
  log(gatewayProblem)
}
