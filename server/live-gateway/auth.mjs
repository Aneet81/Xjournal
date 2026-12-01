import { checkTalkAccess } from '../../supabase/functions/_shared/talk-access.mjs';
// No credentials or content are logged or persisted. Never authorize from user_metadata.
export function ownerAuthenticator({supabaseURL, publishableKey, fetcher=fetch}) {
  const url=new URL(supabaseURL);
  if(url.protocol!=='https:' || !url.hostname.endsWith('.supabase.co') || url.pathname!=='/' || url.search || url.hash || url.username || url.password || url.port || !publishableKey?.startsWith('sb_publishable_')) throw Error('Invalid server Auth configuration');
  return async (authorization, signal) => {
    const access = await checkTalkAccess(url, {Authorization: authorization, apikey: publishableKey}, signal, fetcher);
    return access.grant ?? null;
  };
}
