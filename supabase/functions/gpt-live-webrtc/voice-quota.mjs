import { readBounded } from "../_shared/http.mjs"
import { uuidPattern } from "../_shared/talk-access.mjs"

// attach must supply authoritative media-stop evidence and terminal events scoped to
// the provider session. No hosted adapter satisfies that contract yet.
export function createVoiceQuota({ base, serviceKey, attach, fetcher = fetch, now = Date.now,
  schedule = (callback, delay) => { const timer = setTimeout(callback, delay); return () => clearTimeout(timer) },
  confirmationMs = 15_000 }) {
  async function rpc(name, body, signal) {
    const response = await fetcher(new URL("/rest/v1/rpc/" + name, base), {
      method: "POST", redirect: "error", signal,
      headers: { apikey: serviceKey, Authorization: "Bearer " + serviceKey, "Content-Type": "application/json" },
      body: JSON.stringify(body),
    })
    if (!response.ok) throw Error("Voice quota unavailable")
    return JSON.parse(await readBounded(response.body, signal, 16_384))
  }

  return {
    async reserve(owner, signal, talkID) {
      if (!serviceKey) throw Error("Voice quota unavailable")
      const result = await rpc("reserve_talk_voice", { p_owner: owner, ...(talkID && { p_talk: talkID }) }, signal)
      if (result?.status === "denied") return null
      const deadline = Date.parse(result?.deadline)
      if (result?.status !== "reserved" || typeof result.id !== "string" || !uuidPattern.test(result.id) ||
          !Number.isSafeInteger(result.seconds) || result.seconds < 1 ||
          !Number.isFinite(deadline) || deadline <= now()) throw Error("Invalid voice reservation")
      return { id: result.id, seconds: result.seconds, deadline }
    },

    async settle(id, seconds, signal) {
      if (!serviceKey) throw Error("Voice quota unavailable")
      return rpc("settle_talk_voice", { p_id: id, p_seconds: seconds }, signal)
    },

    async supervise(sessionID, reservation, signal) {
      const channel = await attach(sessionID, signal)
      let armed = false
      try { armed = await channel.arm(reservation.deadline, signal) === true } catch {}
      if (!armed || signal.aborted || now() >= reservation.deadline) {
        try { await channel.requestClose() } finally { channel.dispose() }
        throw Error("Voice deadline unavailable")
      }
      let stoppedAt, used, final = false
      const cancelDeadline = schedule(() => {
        if (stoppedAt === undefined) void Promise.resolve().then(() => channel.requestClose()).catch(() => {})
      }, reservation.deadline - now())
      const cancelConfirmation = schedule(() => channel.dispose(), reservation.deadline - now() + confirmationMs)
      const completion = (async () => {
        try {
          for await (const event of channel.events) {
            if (event.type === "media.stopped" && Number.isFinite(event.at)) stoppedAt ??= event.at
            if (event.type === "session.closed" && event.session?.id === sessionID && !final) {
              final = true
              const value = event.usage?.seconds
              if (typeof value === "number" && Number.isFinite(value) && value >= 0) used = Math.ceil(value)
            }
            if (stoppedAt > reservation.deadline || used > reservation.seconds) return false
            if (stoppedAt !== undefined && final && used !== undefined) {
              return (await rpc("settle_talk_voice", { p_id: reservation.id, p_seconds: used },
                AbortSignal.timeout(5000))) === true
            }
          }
          return false
        } catch {
          return false
        } finally {
          cancelDeadline()
          cancelConfirmation()
          channel.dispose()
        }
      })()
      return { completion }
    },
  }
}

// The independent supervisor accepts loopback locally and trusted HTTPS in hosted mode.
export function createRemoteVoiceQuota({ base, serviceKey, supervisorURL, secret, hosted = false, fetcher = fetch, now = Date.now }) {
  const url = new URL(supervisorURL)
  const allowedOrigin = hosted ? url.protocol === "https:" && url.hostname.includes(".") && !url.port
    : url.protocol === "http:" && url.hostname === "127.0.0.1"
  if (!allowedOrigin || url.pathname !== "/arm" ||
      url.username || url.password || url.search || url.hash || typeof secret !== "string" || secret.length < 32) {
    throw Error("Invalid cutoff service configuration")
  }
  const { reserve, settle } = createVoiceQuota({ base, serviceKey, fetcher, now })
  const readinessURL = new URL("/ready", url)
  const headers = { Authorization: "Bearer " + secret }
  return {
    reserve, settle,
    async isReady(signal) {
      try {
        const result = await fetcher(readinessURL, { headers, redirect: "error", signal })
        if (!result.ok) {
          await result.body?.cancel()
          return false
        }
        return JSON.parse(await readBounded(result.body, signal, 1024))?.ready === true
      } catch {
        return false
      }
    },
    async supervise(sessionID, reservation, signal) {
      const result = await fetcher(url, {
        method: "POST", redirect: "error", signal,
        headers: { ...headers, "Content-Type": "application/json" },
        body: JSON.stringify({ sessionID, reservation }),
      })
      if (!result.ok || JSON.parse(await readBounded(result.body, signal, 1024))?.armed !== true) {
        throw Error("Cutoff service unavailable")
      }
    },
  }
}
