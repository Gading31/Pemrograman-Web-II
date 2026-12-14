import { reject, uuid } from "./security.mjs";

export function createUpstream(base,key,fetcher=fetch) {
  const url=new URL(base);
  if (url.username || url.password || url.search || url.hash || url.pathname!=="/" ||
      !(url.protocol==="https:" || (url.protocol==="http:" && url.hostname==="127.0.0.1"))) throw new Error("Origin Supabase tidak valid.");
  if (!/^sb_publishable_[A-Za-z0-9_-]+$/.test(key)) {
    try {
      const parts=key.split("."),header=JSON.parse(Buffer.from(parts[0],"base64url")),claims=JSON.parse(Buffer.from(parts[1],"base64url"));
      if(parts.length!==3 || !parts[2] || header.alg!=="HS256" || claims.role!=="anon" ||
        !["supabase","supabase-demo"].includes(claims.iss) || !Number.isSafeInteger(claims.exp) || claims.exp<=Date.now()/1000) throw Error();
    } catch { throw new Error("Key publik Supabase tidak valid."); }
  }
  async function call(path,{method="GET",body,token,assignment,kind="data"}={}) {
    const headers={apikey:key,Accept:"application/json"};
    if(token) headers.Authorization="Bearer "+token;
    if(assignment) headers["X-Active-Assignment"]=assignment;
    if(body!==undefined) headers["Content-Type"]="application/json";
    const unavailable=kind==="data"?"DATA_API_UNAVAILABLE":"AUTH_UNAVAILABLE";
    let response,data;
    try {
      response=await fetcher(new URL(path,url),{method,headers,body:body===undefined?undefined:JSON.stringify(body),
        redirect:"error",signal:AbortSignal.timeout(6500),cache:"no-store"});
      const content=await response.text(); data=content?JSON.parse(content):null;
    } catch { reject(503,unavailable); }
    if(response.ok) return data;
    if(response.status===429) reject(429,"RATE_LIMITED");
    // PostgREST can map an unmapped PostgreSQL SQLSTATE (including P0002)
    // to HTTP 500. Classify known database outcomes before transport outages.
    if(kind==="login" && (data?.error_code==="invalid_credentials" || data?.error==="invalid_grant")) reject(401,"INVALID_CREDENTIALS");
    if(kind==="auth" && [401,403,404].includes(response.status)) reject(401,"SESSION_INVALID");
    if(kind==="data") {
      if(response.status===401) reject(401,"SESSION_INVALID");
      if(data?.code==="42501") reject(403,"ACCESS_DENIED");
      if(data?.code==="23505" || data?.code==="23P01") reject(409,"CONFLICT");
      if(data?.code==="P0001" && /^[A-Z_]{3,45}$/.test(data.message)) reject(409,data.message);
      if(data?.code==="P0002") reject(404,"NOT_FOUND");
      if(/^2[23]/.test(data?.code??"")) reject(422,"INVALID_DATA");
    }
    reject(503,unavailable);
  }
  function tokens(data) {
    if (!data?.access_token || !data.refresh_token || !uuid(data.user?.id) || !Number.isSafeInteger(data.expires_at)) reject(503,"AUTH_UNAVAILABLE");
    return data;
  }
  return {
    login:async(email,password)=>tokens(await call("/auth/v1/token?grant_type=password",{kind:"login",method:"POST",body:{email,password}})),
    rotate:async(refresh_token)=>tokens(await call("/auth/v1/token?grant_type=refresh_token",{kind:"auth",method:"POST",body:{refresh_token}})),
    user:token=>call("/auth/v1/user",{token,kind:"auth"}),
    logout:token=>call("/auth/v1/logout?scope=local",{token,method:"POST",kind:"auth"}),
    bootstrap:token=>call("/rest/v1/rpc/nusantara_auth_bootstrap",{token,method:"POST",body:{}}),
    permissions:(token,a)=>call("/rest/v1/role_permissions?select=permission_key&role_key=eq."+encodeURIComponent(a.role_key)+"&order=permission_key",{token,assignment:a.assignment_id}),
    async scope(token,assignment) {
      const resources={organizations:"organization_id,display_name",regions:"region_id,display_name",branches:"branch_id,region_id,display_name",warehouses:"warehouse_id,branch_id,display_name"};
      return Object.fromEntries(await Promise.all(Object.entries(resources).map(async([table,fields])=>[table,await call("/rest/v1/"+table+"?select="+fields,{token,assignment})])));
    },
    read:(token,assignment,operation,input)=>operation==="shiftReconciliation"
      ?call("/rest/v1/rpc/nusantara_shift_reconciliation",{method:"POST",token,assignment,body:{shift_id:input.shift}})
      :call("/rest/v1/rpc/"+(["pricePreview","stockLedger","stockPreview","transferEvents","supplyOrigins"].includes(operation)?"nusantara_inspect":"nusantara_read"),{method:"POST",token,assignment,body:{operation,input}}),
    write:(token,assignment,operation,input,request_key)=>call("/rest/v1/rpc/nusantara_write",{method:"POST",token,assignment,body:{operation,input,request_key}}),
    writeStatus:(token,assignment,request_key)=>call("/rest/v1/rpc/nusantara_write_status",{method:"POST",token,assignment,body:{request_key}})
  };
}
