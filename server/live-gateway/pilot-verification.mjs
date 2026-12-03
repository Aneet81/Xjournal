import {createHash} from 'node:crypto'
import {DAY_FIELDS,validJournalDate} from './get-day.mjs'

const object=value=>value!==null&&typeof value==='object'&&!Array.isArray(value)
const digest=value=>createHash('sha256').update(JSON.stringify(value)).digest('hex')
export const dayFingerprint=fields=>digest(DAY_FIELDS.map(key=>fields[key]))
export const journalFingerprint=fields=>digest(fields.journal)
export const journalWords=text=>text.toLowerCase().match(/[a-z0-9]+(?:['’][a-z0-9]+)?/g)??[]
export const wordsFingerprint=words=>digest(words)

// Operator-only expectations never enter prompts, tool definitions or tool outputs.
// Raw arguments/results exist only during this synchronous check, never in the trace.
export function pilotVerification(config,observe) {
  if(config===undefined)return undefined
  if(!object(config)||!Array.isArray(config.records)||config.records.length!==2||typeof observe!=='function')throw Error('Invalid pilot verification')
  const records=config.records
  for(const [index,record] of records.entries()) {
    if(!object(record)||record.case!==['A','B'][index]||!validJournalDate(record.date)||
      !Number.isInteger(record.journalWordCount)||record.journalWordCount<1||record.journalWordCount>100||
      !['fieldsSHA256','journalSHA256','journalWordsSHA256'].every(key=>typeof record[key]==='string'&&/^[a-f0-9]{64}$/.test(record[key])))throw Error('Invalid pilot verification')
  }
  if(records[0].date===records[1].date)throw Error('Duplicate pilot verification date')
  const verifyTool=({binding,responseID,delegationID,callID,tool,arguments:args,serialized})=>{
    if(tool!=='get_day')return
    const result=JSON.parse(serialized)
    const expected=records.find(record=>record.date===args?.date)
    const fields=result?.fields
    const comparable=result?.status==='found'&&object(fields)&&DAY_FIELDS.every(key=>Object.hasOwn(fields,key))
    observe({stage:'tool_verification',providerID:binding.providerID,talkID:binding.talkID,responseID,delegationID,callID,
      requestedCase:expected?.case??'unplanned',
      returnedCase:comparable?(records.find(record=>record.date===fields.dayKey)?.case??'unplanned'):'none',
      dateMatchesResult:comparable?fields.dayKey===args?.date:null,
      fieldsMatch:comparable&&expected?dayFingerprint(fields)===expected.fieldsSHA256:null,
      journalMatch:comparable&&expected?journalFingerprint(fields)===expected.journalSHA256:null})
  }
  const verifyResponse=({binding,responseID,delegationID,response})=>{
    const text=(Array.isArray(response?.output)?response.output:[]).filter(item=>item?.type==='message'&&item.role==='assistant')
      .flatMap(item=>Array.isArray(item.content)?item.content:[]).filter(part=>part?.type==='output_text'&&typeof part.text==='string').map(part=>part.text).join('\n')
    const bounded=text.length<=24000,words=bounded?journalWords(text):[]
    const matches=records.map(record=>{
      for(let index=0;index+record.journalWordCount<=words.length;index++){
        if(wordsFingerprint(words.slice(index,index+record.journalWordCount))===record.journalWordsSHA256)return true
      }
      return false
    })
    observe({stage:'response_verification',providerID:binding.providerID,talkID:binding.talkID,responseID,delegationID,
      hasAssistantText:text.length>0,textWithinBound:bounded,quoteMatchesA:bounded?matches[0]:null,quoteMatchesB:bounded?matches[1]:null})
  }
  return {verifyTool,verifyResponse}
}
