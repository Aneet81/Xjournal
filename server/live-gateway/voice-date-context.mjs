// Capture one trusted call-start date. No rollover timer, calendar expiry or call deadline.
export function voiceDateContext(timeZone,{now=Date.now}={}) {
 const formatter=new Intl.DateTimeFormat('en-CA',{timeZone,year:'numeric',month:'2-digit',day:'2-digit'})
 const key=formatter.format(new Date(now()))
 return Object.freeze({key,timeZone,context:`Trusted conversation-start local calendar date: ${key}. Time zone: ${timeZone}. Keep this date as the fixed reference for this entire call, including across midnight. Resolve today, yesterday and other relative dates against this conversation-start date. Do not advance or expire this context during the call or require a restart. Preserve resolved absolute dates for ongoing reads; an explicit date or correction from the user still selects that requested date. A month/day without a year uses the selected historical year, otherwise this conversation-start year. Clarify ambiguous numeric dates. This is the conversation's date anchor, not a fresh wall-clock reading; do not claim current-clock access. Do not guess an ambiguous date or claim a failed read succeeded.`})
}
