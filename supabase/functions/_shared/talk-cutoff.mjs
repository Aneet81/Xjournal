export const talkLimitMS = 60_000

// Keep the Edge worker alive through the deadline and provider close acknowledgment.
export function talkCutoff({ attach, waitUntil, now = () => performance.now(),
  sleep = ms => new Promise(resolve => setTimeout(resolve, ms)), reportFailure = () => console.warn("Talk cutoff unconfirmed") }) {
  if (typeof waitUntil !== "function") throw Error("Talk deadline worker is unavailable")
  return async (sessionID, deadline) => {
    let peer = await attach(sessionID)
    const task = (async () => {
      try {
        const delay = sleep(Math.max(0, deadline - now()))
        await Promise.race([delay, peer.closed])
        if (peer.confirmed()) return
        // An early disconnect does not move the cutoff. Reattach once if the control socket was lost.
        await delay
        try { await peer.closeSession() }
        catch {
          peer.dispose()
          peer = await attach(sessionID)
          if (!peer.confirmed()) await peer.closeSession()
        }
        await Promise.race([peer.closed, sleep(8_000)])
        if (!peer.confirmed()) throw Error("Unconfirmed close")
      } catch { reportFailure() }
      finally { peer.dispose() }
    })()
    waitUntil(task)
  }
}
