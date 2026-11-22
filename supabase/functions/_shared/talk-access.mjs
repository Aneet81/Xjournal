export const uuidPattern = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i

export function validBearer(value) {
  return typeof value === "string" && value.length <= 16384 &&
    /^Bearer [\w-]+\.[\w-]+\.[\w-]+$/.test(value)
}

export async function checkTalkAccess(base, headers, signal, fetcher) {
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
  return { grant }
}
