export const uuidPattern = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i

export function validBearer(value) {
  return typeof value === "string" && value.length <= 16384 &&
    /^Bearer [\w-]+\.[\w-]+\.[\w-]+$/.test(value)
}

export async function checkTalkAccess(base, headers, signal, fetcher) {
  if (!validBearer(headers.Authorization)) return { status: 401 }
  const request = (path, init = {}) => fetcher(new URL(path, base), {
    headers, signal, redirect: "error", ...init,
  })
  const rpc = name => request("/rest/v1/rpc/" + name, {
    method: "POST", headers: { ...headers, "Content-Type": "application/json" }, body: "{}",
  })
  const userResponse = await request("/auth/v1/user")
  if (!userResponse.ok) return { status: [401, 403].includes(userResponse.status) ? 401 : 503 }
  const user = await userResponse.json()
  if (typeof user?.id !== "string" || !uuidPattern.test(user.id) || !user.email_confirmed_at) return { status: 403 }
  const owner = await rpc("is_journal_owner")
  if (!owner.ok) return { status: [401, 403].includes(owner.status) ? 403 : 503 }
  if (await owner.json() !== true) return { status: 403 }
  const access = await rpc("journal_gateway_access")
  if (!access.ok) return { status: [401, 403].includes(access.status) ? 403 : 503 }
  const grant = await access.json()
  if (grant?.owner !== user.id.toLowerCase() || typeof grant.sessionID !== "string" ||
      !uuidPattern.test(grant.sessionID) || !Number.isSafeInteger(grant.expiresAt) || grant.expiresAt <= Date.now()) {
    return { status: 403 }
  }
  const consentURL = new URL("/rest/v1/hwmt_backend_settings", base)
  consentURL.search = new URLSearchParams({ select: "ai_consent_version,ai_consent_id", user_id: "eq." + grant.owner })
  const consent = await fetcher(consentURL, { headers, signal, redirect: "error" })
  if (!consent.ok) return { status: 503 }
  const rows = await consent.json()
  if (!Array.isArray(rows) || rows.length !== 1 || !rows[0] || rows[0].ai_consent_version !== 1 || !uuidPattern.test(rows[0].ai_consent_id ?? "")) return { status: 403 }
  if (grant.expiresAt <= Date.now()) return { status: 403 }
  signal?.throwIfAborted()
  return { grant: { ...grant, consentID: rows[0].ai_consent_id } }
}

export function sameTalkAccess(current, original) {
  return !!current && !!original && current.owner === original.owner && current.sessionID === original.sessionID && current.consentID === original.consentID
}
