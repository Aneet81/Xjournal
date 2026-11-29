import { json, readBounded } from "../_shared/http.mjs"
import { uuidPattern } from "../_shared/talk-access.mjs"

// One source-revision reservation and saved result for every signed-in account.
export function createOrganizationAdmission({ supabaseURL, admissionKey,
  providerEnabled = false, outputTokenCap = 65536, fetcher = fetch }) {
  const disabled = transcript => json(503, {
    code: "openai_disabled", accessVerified: true, transcriptRevision: transcript.revision,
  })
  return {
    async reserve({ grant, input, transcript, signal }) {
      if (providerEnabled !== true) return disabled(transcript)
      if (!admissionKey || !Number.isSafeInteger(outputTokenCap) || outputTokenCap < 16 || outputTokenCap > 65536) {
        return json(503, { error: "Talk admission unavailable" })
      }
      const identity = { p_owner: grant.owner, p_conversation: input.sessionID, p_revision: input.revision }
      const rpc = async (name, body, rpcSignal = signal) => {
        const response = await fetcher(new URL("/rest/v1/rpc/" + name, supabaseURL), {
          method: "POST", redirect: "error", signal: rpcSignal,
          headers: { apikey: admissionKey, Authorization: "Bearer " + admissionKey, "Content-Type": "application/json" },
          body: JSON.stringify(body),
        })
        if (!response.ok) throw Error("Talk admission unavailable")
        return JSON.parse(await readBounded(response.body, rpcSignal, 2 * 1024 * 1024))
      }
      let slot
      try { slot = await rpc("reserve_talk_organization", identity) }
      catch { return json(503, { error: "Talk admission unavailable" }) }
      if (slot?.status === "pending") return json(429, { error: "Talk organization already reserved" })
      if (slot?.status === "stale") return json(409, { error: "Confirmed Talk transcript not available" })
      if (slot?.status === "complete") return { result: slot.result }
      if (slot?.status !== "reserved" || typeof slot.claim !== "string" || !uuidPattern.test(slot.claim)) {
        return json(503, { error: "Talk admission unavailable" })
      }
      return {
        outputTokenCap, recheck: true,
        save: completed => rpc("complete_talk_organization", { ...identity, p_claim: slot.claim, p_result: completed }),
        failed: () => rpc("fail_talk_organization", { ...identity, p_claim: slot.claim }, AbortSignal.timeout(5000)),
      }
    },
  }
}
