import assert from "node:assert/strict"
import test from "node:test"
import { createRemoteVoiceQuota, createVoiceQuota } from "./voice-quota.mjs"

const owner = "00000000-0000-0000-0000-000000000001"
const id = "00000000-0000-0000-0000-000000000002"
const provider = "fixture-live"
const final = seconds => ({ type: "session.closed", session: { id: provider }, usage: { seconds } })

function fixture({ stop = "timely", admit = "reserved", armed = true } = {}) {
  let now = 1_000
  let controller
  let disposed = false
  const events = new ReadableStream({ start(value) { controller = value }, cancel() { disposed = true } })
  const deadline = now + 10_000
  let mediaActive = true
  let closeRequests = 0
  const calls = [], scheduled = []
  const emit = event => controller.enqueue(event)
  const quota = createVoiceQuota({
    base: "https://fixture.supabase.co", serviceKey: "mock-service", now: () => now, confirmationMs: 100,
    schedule(callback, delay) {
      const timer = { at: now + delay, callback, cancelled: false }
      scheduled.push(timer)
      return () => { timer.cancelled = true }
    },
    async fetcher(url, init) {
      const op = new URL(url).pathname.split("/").at(-1)
      const body = JSON.parse(init.body)
      assert.equal(init.headers.Authorization, "Bearer mock-service")
      calls.push({ op, body })
      if (op === "reserve_talk_voice") {
        assert.equal(body.p_owner, owner)
        if (admit === "down") return new Response(null, { status: 503 })
        return Response.json({ status: admit, id, seconds: 10, deadline: new Date(deadline).toISOString() })
      }
      assert.equal(op, "settle_talk_voice")
      return Response.json(true)
    },
    async attach(sessionID) {
      assert.equal(sessionID, provider)
      return {
        events,
        async arm(target) { assert.equal(target, deadline); return armed },
        async requestClose() {
          closeRequests++
          if (stop === "timely") {
            mediaActive = false
            emit({ type: "media.stopped", at: now })
          }
        },
        dispose() {
          if (!disposed) { disposed = true; controller.close() }
        },
      }
    },
  })
  return {
    deadline, quota, calls, emit,
    get active() { return mediaActive },
    get requests() { return closeRequests },
    async advance(target) {
      for (const timer of scheduled.filter(timer => !timer.cancelled && timer.at <= target)) {
        if (timer.cancelled || timer.at < now) continue
        now = timer.at
        timer.callback()
        await Promise.resolve()
      }
      now = target
      await new Promise(resolve => setImmediate(resolve))
    },
  }
}

async function start(f) {
  const signal = new AbortController().signal
  const reservation = await f.quota.reserve(owner, signal)
  return f.quota.supervise(provider, reservation, signal)
}

test("media stops at reserved deadline; delayed duplicate terminal usage settles once", async () => {
  const f = fixture()
  const { completion } = await start(f)
  f.emit({ type: "session.usage.updated", usage: { seconds: 7 } })
  f.emit({ type: "session.usage.updated", usage: { seconds: 7 } })
  await f.advance(f.deadline - 1)
  assert.equal(f.active, true)
  assert.equal(f.requests, 0)
  await f.advance(f.deadline)
  assert.equal(f.active, false)
  assert.equal(f.requests, 1)
  assert.equal(f.calls.length, 1)
  await f.advance(f.deadline + 30)
  f.emit(final(9.1))
  f.emit(final(9.1))
  assert.equal(await completion, true)
  assert.deepEqual(f.calls.slice(1), [{ op: "settle_talk_voice", body: { p_id: id, p_seconds: 10 } }])
})

test("close acknowledgement or usage alone cannot settle without confirmed media stop", async () => {
  const f = fixture({ stop: "missing" })
  const { completion } = await start(f)
  f.emit(final(10))
  await f.advance(f.deadline + 100)
  assert.equal(f.requests, 1)
  assert.equal(f.active, true)
  assert.equal(await completion, false)
  assert.equal(f.calls.length, 1)
})

test("missing close, missing final usage, late stop and overrun keep the reservation", async () => {
  for (const variant of ["no-close", "no-usage", "late", "overrun"]) {
    const f = fixture({ stop: variant === "late" ? "missing" : "timely" })
    const { completion } = await start(f)
    await f.advance(f.deadline)
    if (variant === "late") f.emit({ type: "media.stopped", at: f.deadline + 1 })
    if (variant !== "no-close") f.emit(final(variant === "no-usage" ? undefined : variant === "overrun" ? 11 : 10))
    await f.advance(f.deadline + 100)
    assert.equal(await completion, false, variant)
    assert.equal(f.calls.length, 1, variant)
  }
})

test("early confirmed stop settles actual use and cancels deadline", async () => {
  const f = fixture()
  const { completion } = await start(f)
  f.emit(final(3))
  f.emit({ type: "media.stopped", at: f.deadline - 7000 })
  assert.equal(await completion, true)
  await f.advance(f.deadline)
  assert.equal(f.requests, 0)
  assert.equal(f.calls[1].body.p_seconds, 3)
})

test("failed cutoff arming withholds readiness and keeps the reservation", async () => {
  const f = fixture({ armed: false })
  await assert.rejects(start(f), /Voice deadline unavailable/)
  assert.equal(f.requests, 1)
  assert.equal(f.calls.length, 1)
})

test("hosted supervisor accepts only HTTPS and sends the cutoff credential without following redirects", async () => {
  const secret = "synthetic-cutoff-secret-value-123"
  const options = {
    base: "https://example.supabase.co", serviceKey: "database-only", hosted: true, secret,
    fetcher: async (url, request) => {
      assert.equal(String(url), "https://cutoff.example.com/arm")
      assert.equal(request.redirect, "error")
      assert.equal(request.headers.Authorization, "Bearer " + secret)
      return Response.json({ armed: true })
    },
  }
  assert.throws(() => createRemoteVoiceQuota({ ...options, supervisorURL: "http://cutoff.example.com/arm" }))
  assert.throws(() => createRemoteVoiceQuota({ ...options, supervisorURL: "https://cutoff.example.com/arm?unexpected=1" }))
  const quota = createRemoteVoiceQuota({ ...options, supervisorURL: "https://cutoff.example.com/arm" })
  await quota.supervise("live_fixture", { id: "fixture" }, AbortSignal.timeout(1000))
})
