// Only production Auth supplies structured identities; scalar identities are trusted test injection.
export function identity(result) {
 if(typeof result==='string')return {owner:result,sessionID:null,expiresAt:Infinity};
 if(!result||typeof result.owner!=='string'||typeof result.sessionID!=='string'||!Number.isSafeInteger(result.expiresAt)||result.expiresAt<=Date.now())return null;
 return result;
}
export async function identify(authenticate,authorization,signal){return identity(await authenticate(authorization,signal));}
