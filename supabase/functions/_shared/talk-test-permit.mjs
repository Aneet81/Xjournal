import { uuidPattern } from "./talk-access.mjs"

export function talkTestPermit({ supabaseURL, serviceKey, attemptID, mode, fetcher = fetch }) {
  if (!serviceKey || !uuidPattern.test(attemptID ?? "") || !["verify", "live"].includes(mode)) throw Error("Talk test permit configuration is unavailable")
  const endpoint = new URL("/rest/v1/rpc/claim_talk_test_operation", supabaseURL)
  return async (operation, grant, talkID, signal) => {
    const response = await fetcher(endpoint, {
      method: "POST", redirect: "error", signal,
      headers: { apikey: serviceKey, Authorization: "Bearer " + serviceKey, "Content-Type": "application/json" },
      body: JSON.stringify({
        p_attempt: attemptID, p_owner: grant.owner, p_auth_session: grant.sessionID,
        p_talk: talkID, p_operation: operation, p_mode: mode,
      }),
    })
    if (!response.ok) throw Error("Talk test permit could not be checked")
    return await response.json() === true
  }
}
