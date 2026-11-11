// No credentials or content are logged or persisted. Never authorize from user_metadata.
export function ownerAuthenticator({supabaseURL, publishableKey, fetcher=fetch}) {
  const url=new URL(supabaseURL);
  if(url.protocol!=='https:' || !url.hostname.endsWith('.supabase.co') || url.pathname!=='/' || url.search || url.hash || url.username || url.password || url.port || !publishableKey?.startsWith('sb_publishable_')) throw Error('Invalid server Auth configuration');
  return async (authorization, signal) => {
    if(typeof authorization!=='string' || authorization.length>16384 || !/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(authorization)) return null;
    const headers={Authorization:authorization,apikey:publishableKey};
    const userResponse=await fetcher(new URL('/auth/v1/user',url),{headers,signal,redirect:'error'});
    if(!userResponse.ok) return null;
    const user=await userResponse.json();
    if(typeof user.id!=='string' || !/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(user.id) || !user.email_confirmed_at) return null;
    const ownerResponse=await fetcher(new URL('/rest/v1/rpc/is_journal_owner',url),{method:'POST',headers:{...headers,'Content-Type':'application/json'},body:'{}',signal,redirect:'error'});
    if(!ownerResponse.ok || await ownerResponse.json()!==true) return null;
    const access=await fetcher(new URL('/rest/v1/rpc/journal_gateway_access',url),{method:'POST',headers:{...headers,'Content-Type':'application/json'},body:'{}',signal,redirect:'error'});
    if(!access.ok)return null;
    const grant=await access.json();
    if(!grant||grant.owner!==user.id.toLowerCase()||typeof grant.sessionID!=='string'||!/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(grant.sessionID)||!Number.isSafeInteger(grant.expiresAt)||grant.expiresAt<=Date.now())return null;
    return {owner:grant.owner,sessionID:grant.sessionID,expiresAt:grant.expiresAt};
  };
}
