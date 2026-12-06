// Test process only. The parent owns both endpoints and kills this process to
// exercise abrupt primary loss without signalling a shared service.
import WebSocket from 'ws'
import {attachSideband} from '../service-sideband.mjs'
import {startJournalService} from '../journal-service.mjs'

process.once('message', async ({env,fixturePort})=>{
 const fixture='127.0.0.1:'+fixturePort
 await startJournalService(env,{
  fetcher:(url,init)=>{
   const target=new URL(url)
   if(!['fixture.supabase.co','api.openai.com'].includes(target.hostname))throw Error('Unexpected fixture destination')
   return fetch('http://'+fixture+target.pathname+target.search,{...init,redirect:'error'})
  },
  attach:(id,key,options)=>attachSideband(id,key,{...options,dial:(url,config)=>{
    const target=new URL(url)
    if(target.hostname!=='api.openai.com')throw Error('Unexpected sideband destination')
    return new WebSocket('ws://'+fixture+target.pathname,config)
  }}),
 })
 process.send('ready')
})
