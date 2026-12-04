// JSON messages exchanged with the phone app over the WebSocket.
import { z } from 'zod'
import { MAX_IMAGE_BASE64 } from './inbox.ts'

/** Claude Code permission request ids: five letters a-z without "l". */
export const REQUEST_ID = /^[a-km-z]{5}$/

const Ask = z
  .object({
    type: z.literal('ask'),
    id: z.string().min(1).max(64),
    text: z.string().max(4000).default(''),
    /** JPEG, base64, taken when the question was asked. */
    image: z.string().max(MAX_IMAGE_BASE64).optional(),
    device: z.enum(['glasses', 'phone']).default('glasses'),
  })
  .refine(a => a.text.trim().length > 0 || a.image !== undefined, { message: 'ask needs text or an image' })

const Permission = z.object({
  type: z.literal('permission'),
  request_id: z.string().regex(REQUEST_ID),
  behavior: z.enum(['allow', 'deny']),
})

const Ping = z.object({ type: z.literal('ping') })

export const PhoneMessage = z.union([Ask, Permission, Ping])
export type PhoneMessage = z.infer<typeof PhoneMessage>
export type AskMessage = z.infer<typeof Ask>
export type PermissionMessage = z.infer<typeof Permission>

export type PermissionRequest = {
  request_id: string
  tool_name: string
  description: string
  input_preview: string
}

/** Every `type` the server sends; protocol.test.ts checks this against ServerMessage and the examples. */
export const SERVER_MESSAGE_TYPES = [
  'hello',
  'ack',
  'reply',
  'permission_request',
  'permission_done',
  'permission_closed',
  'pong',
  'error',
] as const

export type ServerMessage =
  | { type: 'hello'; server: 'glasses-channel'; version: string }
  | { type: 'ack'; id: string }
  | { type: 'reply'; text: string; reply_to?: string; at: string }
  | ({ type: 'permission_request' } & PermissionRequest)
  | { type: 'permission_done'; request_id: string; behavior: 'allow' | 'deny' }
  /** The prompt was answered somewhere else (the terminal); stop asking. */
  | { type: 'permission_closed'; request_id: string }
  | { type: 'pong' }
  | { type: 'error'; message: string; id?: string }
