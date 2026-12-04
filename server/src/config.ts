// Local state lives in %USERPROFILE%\.glasses-channel (or $GLASSES_CHANNEL_HOME).
// Nothing in here is ever served over HTTP.
import { randomBytes } from 'node:crypto'
import { appendFileSync, existsSync, mkdirSync, readFileSync, renameSync, statSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'

export const DEFAULT_PORT = 18790

export type Config = {
  home: string
  port: number
  /** Tailscale logins allowed to connect through `tailscale serve`. Empty = any login with the token. */
  allowedLogins: string[]
  inboxDir: string
  tokenFile: string
  runtimeFile: string
  logFile: string
  configFile: string
}

export function homeDir(env: NodeJS.ProcessEnv = process.env): string {
  return env.GLASSES_CHANNEL_HOME || join(homedir(), '.glasses-channel')
}

function readJsonObject(file: string): Record<string, unknown> {
  if (!existsSync(file)) return {}
  const text = readFileSync(file, 'utf8')
  let parsed: unknown
  try {
    parsed = JSON.parse(text)
  } catch (e) {
    throw new Error(`${file} is not valid JSON: ${e instanceof Error ? e.message : e}`)
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new Error(`${file} must contain a JSON object`)
  }
  return parsed as Record<string, unknown>
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const home = homeDir(env)
  mkdirSync(home, { recursive: true })
  const configFile = join(home, 'config.json')
  const raw = readJsonObject(configFile)

  const p = raw.port
  const port = typeof p === 'number' && Number.isInteger(p) && p >= 0 && p < 65536 ? p : DEFAULT_PORT
  const allowedLogins = Array.isArray(raw.allowedLogins)
    ? raw.allowedLogins.filter((x): x is string => typeof x === 'string' && x.length > 0).map(s => s.toLowerCase())
    : []

  return {
    home,
    port,
    allowedLogins,
    inboxDir: join(home, 'inbox'),
    tokenFile: join(home, 'token'),
    runtimeFile: join(home, 'runtime.json'),
    logFile: join(home, 'server.log'),
    configFile,
  }
}

/** Merge `patch` into config.json, keeping keys this version does not know. */
export function saveConfigPatch(cfg: Config, patch: Record<string, unknown>): void {
  const merged = { ...readJsonObject(cfg.configFile), ...patch }
  writeAtomic(cfg.configFile, JSON.stringify(merged, null, 2) + '\n')
}

export function loadOrCreateToken(cfg: Config): string {
  if (existsSync(cfg.tokenFile)) {
    const t = readFileSync(cfg.tokenFile, 'utf8').trim()
    if (t.length >= 32) return t
  }
  const token = randomBytes(32).toString('base64url')
  writeFileSync(cfg.tokenFile, token + '\n', { mode: 0o600 })
  return token
}

export function writeRuntime(cfg: Config, info: { port: number; pid: number }): void {
  writeAtomic(cfg.runtimeFile, JSON.stringify({ ...info, startedAt: new Date().toISOString() }, null, 2) + '\n')
}

export function readRuntime(cfg: Config): { port: number; pid: number } | null {
  try {
    const r = readJsonObject(cfg.runtimeFile)
    return typeof r.port === 'number' && typeof r.pid === 'number' ? { port: r.port, pid: r.pid } : null
  } catch {
    return null
  }
}

function writeAtomic(file: string, text: string): void {
  const tmp = `${file}.${process.pid}.tmp`
  writeFileSync(tmp, text)
  renameSync(tmp, file)
}

/** Log to stderr (stdout carries MCP) and to a small file next to the state. */
export function createLogger(logFile: string): (msg: string) => void {
  return (msg: string) => {
    const line = `${new Date().toISOString()} ${msg}\n`
    process.stderr.write(`glasses-channel: ${msg}\n`)
    try {
      if (existsSync(logFile) && statSync(logFile).size > 1024 * 1024) writeFileSync(logFile, '')
      appendFileSync(logFile, line)
    } catch {
      // logging must never take the server down
    }
  }
}
