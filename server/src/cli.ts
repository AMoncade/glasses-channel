// node src/cli.ts pair   → print what to type in the phone app (and remember your Tailscale login)
import { loadConfig, loadOrCreateToken, saveConfigPatch } from './config.ts'
import { httpsEnabled, ownerLogin, phoneUrl, readStatus, tailscaleExe } from './tailscale.ts'

function pair(): number {
  const cfg = loadConfig()
  const token = loadOrCreateToken(cfg)
  const status = readStatus()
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

  out.push(
    '',
    'In the phone app settings:',
    `  Server URL: ${(status && phoneUrl(status)) ?? 'wss://<this-pc>.<your-tailnet>.ts.net/ws'}`,
    `  Token:      ${token}`,
    '',
    'Keep the token private: with it and access to your tailnet, someone can talk to your Claude Code session.',
  )
  process.stdout.write(out.join('\n') + '\n')
  return 0
}

const cmd = process.argv[2]
if (cmd === 'pair') process.exit(pair())
process.stderr.write('usage: node src/cli.ts pair\n')
process.exit(2)
