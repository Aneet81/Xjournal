import {createLiveGateway} from './gateway.mjs';
import {ownerAuthenticator} from './auth.mjs';
// Deliberate opt-in. No secret creation, rotation or file-based loading.
if(process.env.LIVE_GATEWAY_ENABLED!=='1')throw Error('Live gateway is disabled');
const gateway=createLiveGateway({openAIKey:process.env.OPENAI_API_KEY,authenticate:ownerAuthenticator({supabaseURL:process.env.SUPABASE_URL,publishableKey:process.env.SUPABASE_PUBLISHABLE_KEY})});
const port=Number(process.env.PORT??8787);
if(!Number.isInteger(port)||port<1||port>65535)throw Error('Invalid port');
gateway.server.listen(port,process.env.BIND_HOST??'127.0.0.1');
process.once('SIGTERM',()=>{void gateway.shutdown();});process.once('SIGINT',()=>{void gateway.shutdown();});
