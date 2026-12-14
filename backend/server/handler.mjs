import {randomUUID} from "node:crypto";
import {ApiError,cookie,proofCookie,proofCookieName,localLimiter,reject,sessionId,uuid} from "./security.mjs";

export const readOperations = new Set(["catalog","pricing","inventory","adjustments","distribution","settings","users","shift","shiftReconciliation","quote","sales","receipt","reports","dashboard","audit","pricePreview","stockLedger","stockPreview","transferEvents","supplyOrigins"]);
export const writeOperations = new Set(["category","product","image","price","settings","profile","assignment","location","opening","propose","approve","request","decide","allocate","dispatch","receive","reconcile","resolveCondition","openShift","checkout","closeShift","supervisorCloseShift"]);
function dates(row){ return {absoluteExpiresAt:row.absolute_until,idleExpiresAt:row.idle_until,serverNow:row.db_now}; }
async function body(req) {
  if (req.headers["content-type"]?.split(";")[0].trim()!=="application/json") reject(415,"JSON_REQUIRED");
  const chunks=[];let bytes=0;
  for await(const chunk of req){bytes+=chunk.length;if(bytes>32768) reject(413,"BODY_TOO_LARGE");chunks.push(chunk);}
  let data;try{data=JSON.parse(Buffer.concat(chunks).toString("utf8"));}catch{reject(400,"INVALID_INPUT");}
  if(!data || typeof data!=="object" || Array.isArray(data)) reject(400,"INVALID_INPUT");
  return data;
}
function exact(obj,fields){if(Object.keys(obj).some(k=>!fields.includes(k))) reject(400,"INVALID_INPUT");}
export function makeHandler({store,upstream,origin,limit=localLimiter({max:8,sourceMax:30})}) {
  async function identity(row) {
    if (row.phase!=="IDLE") reject(409,"REFRESH_IN_PROGRESS");
    if (row.access_until-row.db_now<=60000) reject(401,"SESSION_REFRESH_REQUIRED");
    const token=store.vault.open(row,"access"),user=await upstream.user(token);
    if(user?.id!==row.subject) reject(401,"SESSION_INVALID");
    return token;
  }
  async function discovery(token,subject) {
    const data=await upstream.bootstrap(token);
    if(!["ACTIVE","NEEDS_ASSIGNMENT"].includes(data?.status)) reject(403,"APP_ACCESS_DENIED");
    if(data.profile?.user_id!==subject || !Array.isArray(data.assignments)) reject(503,"DATA_API_UNAVAILABLE");
    return data;
  }
  async function context(token,subject,selector) {
    const {assignments}=await discovery(token,subject);
    const assignment=assignments.find(a=>a.assignment_id===selector);
    if(!assignment) reject(403,"ASSIGNMENT_NOT_AVAILABLE");
    const permissions=(await upstream.permissions(token,assignment)).map(r=>r.permission_key);
    if(!permissions.includes("profile.read")) reject(403,"ASSIGNMENT_NOT_AVAILABLE");
    return {assignment,permissions};
  }
  return async function handler(req,res) {
    const requestId=randomUUID();
    const respond=(status,payload)=>{res.statusCode=status;res.end(payload===undefined?undefined:JSON.stringify(payload));};
    res.setHeader("Cache-Control","no-store");res.setHeader("X-Content-Type-Options","nosniff");
    res.setHeader("Content-Type","application/json; charset=utf-8");res.setHeader("Referrer-Policy","no-referrer");
    try {
      const path=req.url.split("?")[0];
      const routes={"/api/auth/login":"POST","/api/auth/session":"GET","/api/auth/assignments":"GET","/api/auth/context":"GET","/api/auth/logout":"POST","/api/auth/refresh":"POST","/api/auth/activity":"POST","/api/foundation/scope":"GET"};
      const [,,area,operation,extra]=path.split("/");
      const reading=area==="read"&&readOperations.has(operation)&&extra===undefined;
      const writing=area==="write"&&writeOperations.has(operation)&&extra===undefined;
      const reconciling=area==="write-status"&&uuid(operation)&&extra===undefined;
      const method=routes[path]??(reading||reconciling?"GET":writing?"POST":null);
      if(!method || !path.startsWith("/api/")) reject(404,"NOT_FOUND");
      if(req.method!==method) reject(405,"METHOD_NOT_ALLOWED");
      if(req.headers.origin && req.headers.origin!==origin) reject(403,"ORIGIN_DENIED");
      let input={};
      if(method==="POST"){
        if(req.headers.origin!==origin || req.headers["x-npos-request"]!=="1") reject(403,"CSRF_DENIED");
        input=await body(req);
      }
      const id=sessionId(req.headers.cookie);
      const deliveryHash=sessionId(req.headers.cookie,proofCookieName);
      if(path==="/api/auth/login"){
        exact(input,["email","password"]);
        if(typeof input.email!=="string" || !input.email.trim() || input.email.length>320 || typeof input.password!=="string" || !input.password || input.password.length>1024) reject(400,"INVALID_INPUT");
        limit(input.email,req.socket.remoteAddress);
        const tokens=await upstream.login(input.email.trim(),input.password);
        try{
          const user=await upstream.user(tokens.access_token);
          if(user?.id!==tokens.user.id) reject(401,"SESSION_INVALID");
          const profile=await discovery(tokens.access_token,user.id);
          if(id) await store.revoke(id);
          const created=await store.create(user.id,tokens);
          res.setHeader("Set-Cookie",[cookie(created.sid,28800),proofCookie("",0)]);
          return respond(200,{state:"NEEDS_ASSIGNMENT",profile:profile.profile,assignments:profile.assignments,...dates(created.row)});
        }catch(error){try{await upstream.logout(tokens.access_token);}catch{/* Best effort; Auth availability is independent. */}throw error;}
      }
      if(!writing && method==="POST") exact(input,[]);
      if(path==="/api/auth/logout"){
        const previous=await store.revoke(id);
        res.setHeader("Set-Cookie",[cookie("",0),proofCookie("",0)]);
        if(previous){try{await upstream.logout(store.vault.open(previous,"access"));}catch{return respond(200,{status:"AUTH_REVOCATION_UNCONFIRMED"});}}
        return respond(204);
      }
      if(path==="/api/auth/refresh") {
        const {row,delivery}=await store.refresh(id,upstream,deliveryHash);
        res.setHeader("Set-Cookie",proofCookie(delivery,Math.max(0,Math.ceil((row.absolute_until-row.db_now)/1000))));
        return respond(200,dates(row));
      }
      const row=await store.get(id,deliveryHash),token=await identity(row);
      if(path==="/api/auth/session"){await discovery(token,row.subject);return respond(200,{authenticated:true,...dates(row)});}
      if(path==="/api/auth/assignments"){const d=await discovery(token,row.subject);return respond(200,{profile:d.profile,assignments:d.assignments});}
      const selector=req.headers["x-active-assignment"];
      if(!uuid(selector)) reject(400,"ASSIGNMENT_REQUIRED");
      const ctx=await context(token,row.subject,selector);
      if(path==="/api/auth/context") return respond(200,ctx);
      if(path==="/api/auth/activity") return respond(200,dates(await store.touch(id)));
      let data;
      if(path==="/api/foundation/scope") data=await upstream.scope(token,selector);
      else if(reconciling) data=await upstream.writeStatus(token,selector,operation);
      else if(writing){
        const key=req.headers["idempotency-key"];
        if(!uuid(key)) reject(400,"IDEMPOTENCY_KEY_REQUIRED");
        data=await upstream.write(token,selector,operation,input,key);
      }else{
        const params=new URL(req.url,origin).searchParams;
        if(params.size>12 || req.url.length>8192) reject(400,"INVALID_INPUT");
        data=await upstream.read(token,selector,operation,Object.fromEntries(params));
      }
      const current=await store.get(id,deliveryHash);
      if(current.subject!==row.subject) reject(401,"SESSION_INVALID");
      const after=await context(token,row.subject,selector);
      if(JSON.stringify(after)!==JSON.stringify(ctx)) reject(403,"ASSIGNMENT_NOT_AVAILABLE");
      return respond(200,{assignmentId:selector,data});
    }catch(error){const e=error instanceof ApiError?error:new ApiError(500,"INTERNAL_ERROR");
      if(["SESSION_REQUIRED","SESSION_EXPIRED","SESSION_INVALID","SESSION_REVOKED","SESSION_REAUTH_REQUIRED"].includes(e.code))
        res.setHeader("Set-Cookie",[cookie("",0),proofCookie("",0)]);
      return respond(e.status,{code:e.code,requestId});}
  };
}
