// Clock metadata only. No model tool, journal input or call deadline.
export function voiceDateContext(timeZone,{now=Date.now}={}) {
 const formatter=new Intl.DateTimeFormat('en-CA',{timeZone,year:'numeric',month:'2-digit',day:'2-digit'})
 const date=at=>formatter.format(new Date(at))
 return {snapshot(){
  const at=now(),key=date(at)
  let low=at,high=at+27*3600000
  while(high-low>1){const middle=Math.floor((low+high)/2);if(date(middle)===key)low=middle;else high=middle}
  return {key,timeZone,delay:Math.max(1,high-at),context:`Trusted current local calendar date: ${key}. Time zone: ${timeZone}. This supersedes earlier clock stamps. This is silent clock metadata; do not announce the update or interrupt the current reading. Resolve relative dates at the time of the user's request; do not reinterpret an already resolved absolute date when its read crosses midnight. A month/day without a year uses the selected historical year, otherwise the current local year. Clarify ambiguous numeric dates. If a tool returns date_context_updated, resolve the request again using its trusted date before requesting another read. If date context is unavailable, ask for an explicit date; do not guess or claim a read succeeded.`}
 }}
}
