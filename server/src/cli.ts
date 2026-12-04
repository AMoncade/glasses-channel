// node src/cli.ts pair   → show what the phone app needs (QR code + text) and remember your Tailscale login
import { loadConfig, loadOrCreateToken, saveConfigPatch } from './config.ts'
import { pairingQr } from './pairing.ts'
import { httpsEnabled, ownerLogin, phoneUrl, readStatus, tailscaleExe } from './tailscale.ts'

async function pair(): Promise<number> {
  const cfg = loadConfig()
  const token = loadOrCreateToken(cfg)
  const status = readStatus()
  const url = status ? phoneUrl(status) : null
  const out: string[] = []

  if (!status) {
    out.push('Tailscale is not running or not installed: start it, then run this again.')
  } else {
    const login = ownerLogin(status)
    if (login && cfg.allowedLogins.length === 0) {
      saveConfigPatch(cfg, { allowedLogins: [login] })
      out.push(`Only your Tailscale login (${login}) may connect through tailscale serve. Edit ${cfg.configFile} to change that.`)
    }
    if (!httpsEnabled(status)) {
      out.push(
        'HTTPS certificates are off in your tailnet. Turn them on: Tailscale admin console > DNS > HTTPS Certificates > Enable.',
      )
    }
    out.push(
      'Expose the server to your tailnet only (run once; it survives reboots):',
      `  & "${tailscaleExe()}" serve --bg --https=443 http://127.0.0.1:${cfg.port}`,
    )
  }

  if (url) {
    out.push('', 'Scan this with the iPhone camera: it opens Glasses Channel and fills in both fields.', '')
    out.push(await pairingQr(url, token))
  }
  out.push(
    'Or type them in the app settings:',
    `  Server URL: ${url ?? 'wss://<this-pc>.<your-tailnet>.ts.net/ws'}`,
    `  Token:      ${token}`,
    '',
    'Keep the token and this QR code private: with them and access to your tailnet, someone can talk to your Claude Code session.',
  )
  process.stdout.write(out.join('\n') + '\n')
  return 0
}

const cmd = process.argv[2]
if (cmd === 'pair') process.exit(await pair())
process.stderr.write('usage: node src/cli.ts pair\n')
process.exit(2)
