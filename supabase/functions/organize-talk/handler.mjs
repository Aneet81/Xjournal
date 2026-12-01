import { legacyWork } from "../_shared/legacy-work-bridge.mjs"
import { json, readBounded } from "../_shared/http.mjs"
import { checkTalkAccess, uuidPattern, validBearer } from "../_shared/talk-access.mjs"

const limit = 2 * 1024 * 1024
const names = ["wakeUp", "studyHours", "workHours", "didRight", "learned", "forTomorrow", "journal", "didWrong", "bedtime"]
export const format = {
  type: "json_schema", name: "full_session_journal", strict: true,
  schema: {
    type: "object", additionalProperties: false, required: [...names, "rating"],
    properties: { ...Object.fromEntries(names.map(name => [name, { type: "string" }])), rating: { type: ["number", "null"] } },
  },
}

// Keep the existing iPhone response contract without caching provider metadata or source text.
export function completedResult(body) {
  if (body?.status !== "completed" || !Array.isArray(body.output) ||
      typeof body.id !== "string" || !body.id || new TextEncoder().encode(body.id).length > 256) return null
  const content = body.output.flatMap(item => Array.isArray(item?.content) ? item.content : [])
  if (content.some(item => item?.type === "refusal")) return null
  const texts = content.filter(item => item?.type === "output_text" && typeof item.text === "string")
  if (texts.length !== 1) return null
  const fields = JSON.parse(texts[0].text)
  if (!fields || Object.keys(fields).length !== names.length + 1 ||
      !names.every(name => typeof fields[name] === "string") ||
      !(fields.rating === null || Number.isFinite(fields.rating))) return null
  const usage = Object.fromEntries(["input_tokens", "output_tokens", "total_tokens"]
    .filter(name => Number.isSafeInteger(body.usage?.[name]) && body.usage[name] >= 0)
    .map(name => [name, body.usage[name]]))
  return { id: body.id, status: "completed", usage, output: [{ content: [{ type: "output_text", text: JSON.stringify(fields) }] }] }
}

export function createHandler({supabaseURL,publishableKey,providerEnabled=false,rpc,fetcher=fetch,maxWaitMs=100000}) {
  const base=new URL(supabaseURL)
  return async request=>{
    if(request.method!=="POST")return json(405,{error:"Use POST"})
    const authorization=request.headers.get("Authorization")
    if(!validBearer(authorization))return json(401,{error:"Sign in required"})
    const signal=AbortSignal.any([request.signal,AbortSignal.timeout(120000)])
    try {
      const access=await checkTalkAccess(base,{Authorization:authorization,apikey:publishableKey},signal,fetcher)
      if(!access.grant)return json(access.status,{error:"Talk access unavailable"})
      const body=JSON.parse(await readBounded(request.body,signal,32768))
      if(!body||Object.keys(body).length!==2||!uuidPattern.test(body.sessionID??"")||!Number.isSafeInteger(body.revision)||body.revision<1)return json(400,{error:"Invalid Talk identity"})
      if(!providerEnabled||typeof rpc!=="function")return json(503,{error:"New work paused"})
      return await legacyWork({grant:access.grant,operation:"talkOrganization",body,rpc,signal,maxWaitMs})
    }catch{return json(503,{error:"Saved Talk retained; reconnect to check its result"})}
  }
}
