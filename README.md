# glasses-channel

Talk to the Claude Code session running on your Windows PC through Meta AI glasses (Ray-Ban
Meta), from anywhere. Ask a question out loud; the iPhone app takes one photo with the
glasses, sends it with your words to your PC over your private Tailscale network, and reads
Claude's answer back through the glasses' speakers. Claude keeps every tool and file your
session has.

```
Glasses ──(Meta DAT: glasses Wi-Fi + Bluetooth)──► iPhone app ──(Tailscale, HTTPS/WebSocket)──► PC: channel server ──(MCP channel)──► Claude Code
```

**Status:** work in progress. See [docs/PLAN.md](docs/PLAN.md) (in French) for the plan and
what is done.

## Pieces

- `server/` — a Claude Code [channel](https://code.claude.com/docs/en/channels) (MCP server,
  Node 24 + TypeScript). Listens on `127.0.0.1` only; the phone reaches it through
  `tailscale serve`. Pushes each question into the session and relays permission prompts to
  the phone.
- `ios/` — the iPhone app (SwiftUI + Meta Wearables Device Access Toolkit), built by GitHub
  Actions on a macOS runner into an unsigned IPA you sideload.

## Security model

- The server binds to `127.0.0.1`; nothing on your home Wi-Fi can reach it.
- Remote access only through `tailscale serve`, which tags each request with the Tailscale
  user it came from; the server can restrict to your login.
- Every phone request also needs a random token stored under `%USERPROFILE%\.glasses-channel\`.
  The token is never served over HTTP.

## Requirements

- Windows PC with Node 24+, Claude Code (claude.ai login: Pro, Max or Ultra) and Tailscale.
- iPhone (iOS 17.2+) with Tailscale, and Meta AI glasses supported by the Device Access
  Toolkit, with Developer Mode on in the Meta AI app.

## PC setup

```powershell
cd server
npm install
npm run pair      # prints the phone URL and token; limits access to your Tailscale login
```

1. Tailscale admin console → **DNS** → **HTTPS Certificates** → Enable (once per tailnet).
   Certificate names (machine and tailnet name) then appear in public Certificate
   Transparency logs.
2. Expose the server to your tailnet only (once; it survives reboots):
   `tailscale serve --bg --https=443 http://127.0.0.1:18790`
3. Start Claude Code with the channel: `.\start-claude.ps1` and confirm the local-development
   prompt. Optional, so Claude can open photos without asking:
   add `"Read(~/.glasses-channel/inbox/**)"` to `permissions.allow` in your Claude Code settings.
4. Test without the phone, from another terminal:
   `cd server; npm run fake-phone -- "Can you hear me?" --once`

The channel runs only while that Claude Code session is open. Permission prompts are sent to
the phone too; whichever answer comes first, phone or terminal, wins.

## iPhone setup

1. Meta AI app: turn on Developer Mode (Settings → App Info → tap the version number five
   times). From 2026-12-09 Meta also requires a verified account in the
   [Wearables Developer Center](https://wearables.developer.meta.com/).
2. Download `GlassesChannel.ipa` from the
   [`ios-latest` pre-release](https://github.com/AMoncade/glasses-channel/releases/tag/ios-latest)
   (Settings → Version in the app shows the commit it was built from).
3. Sideload it with your Apple ID, e.g. AltStore Classic: AltServer on the PC re-signs the app
   before the free 7-day signature expires, as long as it runs and the phone is on the same
   Wi-Fi or plugged in. Turn on Developer Mode on the iPhone (Settings → Privacy & Security).
4. In the app's settings, enter the server URL and token printed by `npm run pair`, then
   link the glasses (opens Meta AI) and allow the camera.

**Free Apple ID:** it cannot get the Hotspot capability the glasses' Wi-Fi video needs, so
the video stream is expected to fail. The app then tries Meta's standalone photo capture
(untested without Wi-Fi), and the phone camera remains available. The Diagnostic section in
Settings shows which path worked.

## Development

`cd server; npm run check` runs the type checker and the tests (a fake Claude Code over
stdio plus a fake phone over WebSocket).

## Credits and disclaimer

Inspired by [VisionClaude](https://github.com/mrdulasolutions/visionclaude) (MIT); see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Not affiliated with, endorsed by or
connected to Anthropic, Meta, Ray-Ban or EssilorLuxottica. Claude is a trademark of
Anthropic. Meta and Ray-Ban Meta are trademarks of their owners.

MIT License.
