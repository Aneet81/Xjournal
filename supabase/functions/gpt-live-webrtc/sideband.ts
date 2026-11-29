import { openAIHeaders } from "../_shared/openai-project.mjs"
import WebSocket from "npm:ws@8.22.2"

export async function attachTalkSideband(sessionID: string, key: string) {
  const url = "wss://api.openai.com/v1/live/sessions/" + encodeURIComponent(sessionID) + "/attach"
  const socket = new WebSocket(url, {
    headers: openAIHeaders(key),
    handshakeTimeout: 5000, maxPayload: 1024 * 1024, perMessageDeflate: false,
  })
  let confirmed = false
  let settle: () => void = () => {}
  const closed = new Promise<void>(resolve => { settle = resolve })
  socket.on("message", (bytes: { toString(): string }) => {
    try {
      if (JSON.parse(bytes.toString()).type !== "session.closed") return
      confirmed = true
      settle()
    } catch { /* Keep content out of logs. */ }
  })
  socket.on("close", settle)
  socket.on("error", settle)
  await new Promise<void>((resolve, reject) => {
    socket.once("open", resolve)
    socket.once("error", reject)
    socket.once("close", () => reject(Error("Talk sideband disconnected")))
  })
  return {
    closed,
    confirmed: () => confirmed,
    closeSession: () => new Promise<void>((resolve, reject) => {
      if (socket.readyState !== WebSocket.OPEN) {
        reject(Error("Talk sideband unavailable"))
        return
      }
      socket.send(JSON.stringify({ type: "session.close" }), (error?: Error) => error ? reject(error) : resolve())
    }),
    dispose: () => socket.terminate(),
  }
}
