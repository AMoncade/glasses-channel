// The QR code `npm run pair` shows: scanning it with the iPhone camera opens the app,
// which fills in the server URL and token by itself.
import QRCode from 'qrcode'

/** URL scheme the iPhone app registers (ios/Config/Info.plist, CFBundleURLSchemes). */
export const APP_SCHEME = 'glasseschannel'

export function pairingLink(serverUrl: string, token: string): string {
  return `${APP_SCHEME}://pair?${new URLSearchParams({ url: serverUrl, token }).toString()}`
}

export function pairingQr(serverUrl: string, token: string): Promise<string> {
  return QRCode.toString(pairingLink(serverUrl, token), { type: 'terminal', small: true, errorCorrectionLevel: 'M' })
}
