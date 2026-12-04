// Reads `tailscale status --json` to find the phone-facing URL and the owner's login.
import { execFileSync } from 'node:child_process'
import { existsSync } from 'node:fs'

type Status = {
  Self?: { DNSName?: string; UserID?: number }
  User?: Record<string, { LoginName?: string }>
  CertDomains?: string[] | null
}

export function tailscaleExe(): string {
  const win = 'C:\\Program Files\\Tailscale\\tailscale.exe'
  return process.platform === 'win32' && existsSync(win) ? win : 'tailscale'
}

export function readStatus(exe = tailscaleExe()): Status | null {
  try {
    return JSON.parse(execFileSync(exe, ['status', '--json'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }))
  } catch {
    return null
  }
}

/** This machine's MagicDNS name, without the trailing dot. */
export function dnsName(status: Status): string | null {
  const name = status.Self?.DNSName?.replace(/\.$/, '')
  return name ? name : null
}

/** wss URL the phone uses once `tailscale serve` proxies HTTPS 443 to the local server. */
export function phoneUrl(status: Status): string | null {
  const name = dnsName(status)
  return name ? `wss://${name}/ws` : null
}

export function ownerLogin(status: Status): string | null {
  const id = status.Self?.UserID
  if (id === undefined) return null
  const login = status.User?.[String(id)]?.LoginName
  return login ? login.toLowerCase() : null
}

/** True when the tailnet has HTTPS certificates turned on (needed for `tailscale serve --https`). */
export function httpsEnabled(status: Status): boolean {
  return Array.isArray(status.CertDomains) && status.CertDomains.length > 0
}
