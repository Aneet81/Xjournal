// Launch decision: every provider request belongs to this existing project.
// Project IDs are public configuration; credentials stay in server secrets.
export const OPENAI_PROJECT_ID = "proj_flpHOl2DVUJT8jbRtkCz8ZEt"

export function requireOpenAIProject(value) {
  if (value !== OPENAI_PROJECT_ID) throw Error("OpenAI project configuration required")
  return OPENAI_PROJECT_ID
}

export function openAIHeaders(key) {
  if (typeof key !== "string" || !key.length) throw Error("OpenAI credential configuration required")
  return { Authorization: "Bearer " + key, "OpenAI-Project": OPENAI_PROJECT_ID }
}
